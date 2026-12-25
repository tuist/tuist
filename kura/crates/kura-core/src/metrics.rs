use std::{
    borrow::Cow,
    collections::HashSet,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use axum::http::StatusCode;
use prometheus_client::{
    encoding::{EncodeLabelSet, LabelSetEncoder, text::encode},
    metrics::{
        counter::Counter,
        family::Family,
        gauge::Gauge,
        histogram::{Histogram, exponential_buckets},
    },
    registry::Registry,
};

use crate::{
    VERSION, artifact::producer::ArtifactProducer, node_location::NodeLocation,
    utils::replication_target_label,
};

#[derive(Clone)]
pub struct Metrics {
    inner: Arc<MetricsInner>,
}

#[doc(hidden)]
pub struct MetricsInner {
    region: String,
    tenant_id: String,
    registry: Arc<Mutex<Registry>>,
    rollout_snapshot: Arc<RolloutSnapshot>,
    http_requests: Family<HttpRequestLabels, Counter>,
    http_request_duration: Histogram,
    internal_backfill_request_duration: Family<InternalBackfillRouteLabels, Histogram>,
    backfill_bodies_peer_requests: Family<BackfillBodiesPeerLabels, Counter>,
    backfill_bodies_peer_label_set: Arc<Mutex<HashSet<String>>>,
    public_request_latency: Family<PublicRequestLatencyLabels, Histogram>,
    public_latency_by_transport: Family<PublicTransportLatencyLabels, Histogram>,
    public_http_latency: Histogram,
    public_grpc_latency: Histogram,
    http_exceptions: Family<HttpExceptionLabels, Counter>,
    artifact_reads: Family<ArtifactOpLabels, Counter>,
    artifact_writes: Family<ArtifactOpLabels, Counter>,
    artifact_read_bytes: Family<ArtifactOpLabels, Counter>,
    artifact_write_bytes: Family<ArtifactOpLabels, Counter>,
    artifact_write_size_bytes: Family<ArtifactRouteLabels, Histogram>,
    artifact_egress_completions: Family<ArtifactOpLabels, Counter>,
    artifact_egress_bytes: Family<ArtifactOpLabels, Counter>,
    artifact_egress_duration: Family<ArtifactRouteLabels, Histogram>,
    artifact_egress_throughput: Family<ArtifactRouteLabels, Histogram>,
    artifact_serving_paths: Family<ArtifactServingPathLabels, Counter>,
    segment_refreshes: Family<SegmentRefreshLabels, Counter>,
    segment_refresh_bytes: Family<SegmentRefreshLabels, Counter>,
    segment_refresh_duration: Family<SegmentRefreshRouteLabels, Histogram>,
    segment_evicted_artifacts: Family<ArtifactOpLabels, Counter>,
    // Age of the youngest content in a ring-evicted segment: how soon after
    // being written an artifact can be shed under size pressure. The claim
    // sizing signal, mirrored to the control plane through the usage batch.
    segment_shed_age_seconds: Histogram,
    disk_pressure_reclaimed_bytes: Counter,
    capacity_eviction_reports_dropped: Counter,
    // Action-cache entries removed by the eviction cascade (an evicted blob
    // taking its referencing entries with it). A healthy nonzero rate is the
    // cascade doing its job; compare against the serve-side presence-gate hit
    // rate, which should trend to zero once the cascade carries the load.
    action_cache_cascade_removed: Counter,
    // Replicated action results this node declined because it lacks a blob they
    // reference while it can serve its own: each one is a hit kept that plain
    // last-writer-wins would have turned into a miss.
    action_cache_unservable_replica_declined: Counter,
    reapi_chunking_events: Family<ReapiChunkingEventLabels, Counter>,
    reapi_chunking_bytes: Family<ReapiChunkingBytesLabels, Counter>,
    reapi_inline_fallbacks: Counter,
    // Cumulative segment fsyncs (group-commit durability + rotation). Compared
    // against kura_artifact_writes_total, its rate shows how hard concurrent
    // writes batch their durability fsyncs (≪ 1 fsync per write under load).
    segment_fsyncs: Counter,
    replication_requests: Family<ReplicationLabels, Counter>,
    replication_request_duration: Family<ReplicationRouteLabels, Histogram>,
    replication_apply_results: Family<ReplicationApplyLabels, Counter>,
    replication_bandwidth_configured_limit_bytes_per_second: Gauge,
    replication_bandwidth_effective_limit_bytes_per_second: Gauge,
    replication_bandwidth_public_latency_target_ms: Gauge,
    multipart_parts: Family<MultipartLabels, Counter>,
    capacity_sheds: Family<CapacityShedLabels, Counter>,
    build_info: Family<BuildInfoLabels, Gauge>,
    node_info: Family<NodeInfoLabels, Gauge>,
    node_geo: Family<NodeGeoLabels, Gauge>,
    file_descriptor_wait: Family<FileDescriptorWaitLabels, Histogram>,
    file_operations: Family<FileOperationLabels, Counter>,
    file_operation_duration: Family<FileOperationRouteLabels, Histogram>,
    file_operation_bytes: Family<FileOperationLabels, Counter>,
    file_descriptor_in_use: Gauge,
    file_descriptor_available: Gauge,
    file_descriptor_waiting: Gauge,
    file_descriptor_capacity: Gauge,
    inflight: Arc<InflightMetrics>,
    hot_read: Arc<HotReadMetrics>,
    hot_write: Arc<HotWriteMetrics>,
    reapi_latency: ReapiLatencyMetrics,
    http_hot: HttpHotMetrics,
    artifact_hot: ArtifactHotMetrics,
    grpc_write_admission: Arc<GrpcWriteAdmissionMetrics>,
    public_request_latency_ewma_ms: Gauge,
    segment_handles_cached: Gauge,
    segment_handle_cache_capacity: Gauge,
    segment_handle_cache_lookups: Family<SegmentHandleCacheLookupLabels, Counter>,
    segment_handle_evictions: Family<SegmentHandleEvictionLabels, Counter>,
    manifest_index_entries: Gauge,
    manifest_cache_bytes: Gauge,
    manifest_cache_capacity_bytes: Gauge,
    manifest_cache_lookups: Family<ManifestCacheLookupLabels, Counter>,
    manifest_cache_admissions: Family<ManifestCacheAdmissionLabels, Counter>,
    manifest_cache_evictions: Family<ManifestCacheEvictionLabels, Counter>,
    manifest_index_rebuilds: Family<ManifestIndexResultLabels, Counter>,
    manifest_index_rebuild_duration: Histogram,
    sync_forward_index_entries: Gauge,
    sync_forward_index_dropped: Counter,
    sync_forward_cursor_lag_entries: Family<SyncPeerLabels, Gauge>,
    sync_forward_cursor_lag_seconds: Family<SyncPeerLabels, Gauge>,
    sync_forward_fell_behind: Family<SyncReasonLabels, Counter>,
    sync_forward_drain_timeout: Counter,
    relaxed_durability_sync_failures: Counter,
    sync_pull_links: Family<SyncLinkLabels, Gauge>,
    region_sync_last_success_age_seconds: Family<SyncRegionLabels, Gauge>,
    region_watermark_age_seconds: Family<SyncRegionLabels, Gauge>,
    region_sync_lag_seconds: Family<SyncRegionLabels, Gauge>,
    region_listing_bound_lag_seconds: Gauge,
    region_sync_entries_listed: Family<SyncRegionLabels, Counter>,
    region_sync_bytes_fetched: Family<SyncRegionLabels, Counter>,
    migration_bridge_armed: Gauge,
    migration_bridge_ready: Gauge,
    migration_bridge_last_proof_age_seconds: Gauge,
    migration_reproof_failures: Counter,
    region_sync_last_cycle_duration_seconds: Family<SyncRegionLabels, Gauge>,
    peer_clock_skew_seconds: Family<SyncPeerLabels, Gauge>,
    gateway_role: Family<GatewayRoleLabels, Gauge>,
    gateway_role_changes: Counter,
    multipart_uploads: Gauge,
    multipart_upload_capacity: Gauge,
    multipart_upload_waiters: Gauge,
    multipart_upload_admissions: Family<MultipartAdmissionLabels, Counter>,
    multipart_upload_admission_duration: Histogram,
    tmp_dir_bytes: Gauge,
    data_dir_bytes: Family<DataDirComponentLabels, Gauge>,
    discovered_peer_nodes: Gauge,
    backfill_horizon_age_ms: Gauge,
    backfill_listing_pages: Counter,
    backfill_listed_tuples: Family<BackfillDecisionLabels, Counter>,
    backfill_bodies: Family<BackfillBodyOutcomeLabels, Counter>,
    backfill_applied_bytes: Counter,
    backfill_retry_backoffs: Family<BackfillRetryLabels, Counter>,
    backfill_pass_listed_tuples: Family<BackfillPassPeerLabels, Gauge>,
    backfill_pass_resolved_tuples: Family<BackfillPassPeerLabels, Gauge>,
    backfill_pass_events: Family<BackfillPassEventLabels, Counter>,
    backfill_ring_fullness_percent: Gauge,
    analytics_events: Family<AnalyticsLabels, Counter>,
    analytics_batches: Family<AnalyticsLabels, Counter>,
    analytics_batch_duration: Family<AnalyticsRouteLabels, Histogram>,
    analytics_queue_depth: Gauge,
    analytics_queue_capacity: Gauge,
    analytics_outbox_depth_entries: Gauge,
    analytics_circuit_state: Family<AnalyticsRouteLabels, Gauge>,
    analytics_circuit_transitions: Family<AnalyticsCircuitTransitionLabels, Counter>,
    segment_generation_counts: Family<SegmentGenerationLabels, Gauge>,
    auth_decisions: Family<AuthDecisionLabels, Counter>,
    auth_decision_duration: Family<AuthDecisionStageLabels, Histogram>,
    auth_cache: Family<AuthCacheLabels, Counter>,
    auth_hot: Arc<AuthHotMetrics>,
    auth_backend_requests: Family<AuthBackendLabels, Counter>,
    auth_backend_duration: Family<AuthBackendRouteLabels, Histogram>,
    process_resident_memory_bytes: Gauge,
    process_resident_anon_bytes: Gauge,
    process_resident_file_bytes: Gauge,
    process_virtual_memory_bytes: Gauge,
    container_memory_current_bytes: Gauge,
    container_memory_pressure_bytes: Gauge,
    container_memory_working_set_bytes: Gauge,
    container_memory_limit_bytes: Gauge,
    container_memory_anon_bytes: Gauge,
    container_memory_file_bytes: Gauge,
    container_memory_kernel_bytes: Gauge,
    container_memory_slab_reclaimable_bytes: Gauge,
    container_memory_slab_unreclaimable_bytes: Gauge,
    container_memory_inactive_file_bytes: Gauge,
    container_memory_reclaimable_inactive_file_bytes: Gauge,
    container_memory_shmem_bytes: Gauge,
    container_memory_file_dirty_bytes: Gauge,
    container_memory_file_writeback_bytes: Gauge,
    container_memory_max_events: Gauge,
    container_memory_oom_events: Gauge,
    container_memory_oom_kill_events: Gauge,
    container_memory_workingset_refault_file: Gauge,
    jemalloc_allocated_bytes: Gauge,
    jemalloc_resident_bytes: Gauge,
    jemalloc_retained_bytes: Gauge,
    rocksdb_block_cache_usage_bytes: Gauge,
    rocksdb_block_cache_pinned_usage_bytes: Gauge,
    rocksdb_block_cache_capacity_bytes: Gauge,
    rocksdb_write_buffer_usage_bytes: Gauge,
    rocksdb_write_buffer_capacity_bytes: Gauge,
    memory_pressure_state: Gauge,
    memory_soft_limit_bytes: Gauge,
    memory_hard_limit_bytes: Gauge,
    memory_protection_min_bytes: Gauge,
    memory_protection_low_bytes: Gauge,
    memory_transient_reserved_bytes: Gauge,
    memory_transient_capacity_bytes: Gauge,
    memory_elastic_transient_capacity_bytes: Gauge,
    memory_elastic_transient_reserved_bytes: Gauge,
    foreground_memory_waiters: Gauge,
    response_stream_pool_capacity_bytes: Gauge,
    response_stream_foreground_pool_capacity_bytes: Gauge,
    response_stream_degraded_slots: Gauge,
    response_stream: Arc<ResponseStreamMetrics>,
    response_stream_waiters: Family<ResponseStreamProtocolLabels, Gauge>,
    response_stream_admissions: Family<ResponseStreamAdmissionLabels, Counter>,
    response_stream_wait_duration: Family<ResponseStreamProtocolLabels, Histogram>,
    memory_pressure_transitions: Family<MemoryPressureTransitionLabels, Counter>,
    background_work_paused: Family<BackgroundWorkerLabels, Gauge>,
    memory_actions: Family<MemoryActionLabels, Counter>,
    memory_action_bytes: Family<MemoryActionLabels, Counter>,
    snapshot_cache_bytes: Gauge,
    snapshot_cache_capacity_bytes: Gauge,
    snapshot_cache_namespaces: Gauge,
    snapshot_cache_entries: Gauge,
    snapshot_cache_nodes: Gauge,
    snapshot_cache_served_full_bytes: Gauge,
    traffic_state: Gauge,
    ready_state: Gauge,
    drain_state: Gauge,
    membership_generation: Gauge,
    membership_peer_changes: Family<MembershipChangeLabels, Counter>,
    initial_discovery_completed: Gauge,
    writer_lock_owned: Gauge,
    writer_lock_acquire_failures: Counter,
    startup_recovery_phase: Gauge,
    startup_recovery_last_progress_timestamp_seconds: Gauge,
    startup_recovery_completed_pages: Gauge,
    startup_recovery_committed_batches: Gauge,

    mmap_partial_page_exemptions: Counter,
    promotion_queue_depth: Gauge,
    promotion_failures: Counter,
    peer_connection_failures: Counter,
    peer_dial_refusals: Family<PeerDialRefusalLabels, Counter>,
    promotion_drops: Family<RefreshTriggerLabels, Counter>,
}

impl std::ops::Deref for Metrics {
    type Target = MetricsInner;

    fn deref(&self) -> &Self::Target {
        &self.inner
    }
}

#[derive(Default)]
struct RolloutSnapshot {
    fd_timeout_count: AtomicU64,
    peer_connection_failure_count: AtomicU64,
}

pub struct InflightMetrics {
    http: Gauge,
    public_http: Gauge,
    grpc: Gauge,
}

pub struct ResponseStreamReservationMetrics {
    reserved_bytes: Gauge,
    active: Gauge,
}

pub struct AnalyticsQueueMetrics {
    enqueued: Counter,
    dropped: Counter,
    depth: Gauge,
    capacity: Gauge,
}

impl AnalyticsQueueMetrics {
    pub fn record_enqueued(&self, capacity: usize, depth: usize) {
        self.enqueued.inc();
        self.update(capacity, depth);
    }

    pub fn record_dropped(&self) {
        self.dropped.inc();
    }

    pub fn update(&self, capacity: usize, depth: usize) {
        self.capacity.set(capacity as i64);
        self.depth.set(depth as i64);
    }
}

struct HotReadMetrics {
    reapi_ok_reads: Counter,
    reapi_ok_read_bytes: Counter,
    streaming_serves: Counter,
    segment_handle_hits: Counter,
    manifest_hits: Counter,
    http_immediate_admissions: Counter,
    http_elastic_admissions: Counter,
    http_wait_duration: Histogram,
    http_waiters: Gauge,
    bytestream_immediate_admissions: Counter,
    bytestream_elastic_admissions: Counter,
    bytestream_wait_duration: Histogram,
    bytestream_waiters: Gauge,
    bytestream_public_latency: Histogram,
}

struct HotWriteMetrics {
    reapi_ok_writes: Counter,
    reapi_ok_write_bytes: Counter,
    reapi_damped_writes: Counter,
    reapi_write_size_bytes: Histogram,
    bytestream_public_latency: Histogram,
}

struct AuthHotMetrics {
    decide_allow: Counter,
    decide_deny: Counter,
    decide_unavailable: Counter,
    decide_duration: Histogram,
    authenticate_access: Counter,
    authenticate_deny: Counter,
    authenticate_unavailable: Counter,
    authenticate_duration: Histogram,
    verify_readable: Counter,
    verify_unreadable: Counter,
    verify_duration: Histogram,
    access_hit: Counter,
    access_stale: Counter,
    access_revalidate: Counter,
    access_miss: Counter,
}

impl AuthHotMetrics {
    fn new(
        decisions: &Family<AuthDecisionLabels, Counter>,
        durations: &Family<AuthDecisionStageLabels, Histogram>,
        cache: &Family<AuthCacheLabels, Counter>,
    ) -> Self {
        let decision = |stage: &str, result: &str| {
            decisions.get_or_create_owned(&AuthDecisionLabels {
                stage: stage.to_owned(),
                result: result.to_owned(),
            })
        };
        let duration = |stage: &str| {
            durations.get_or_create_owned(&AuthDecisionStageLabels {
                stage: stage.to_owned(),
            })
        };
        let cache = |result: &str| {
            cache.get_or_create_owned(&AuthCacheLabels {
                cache: "access".to_owned(),
                result: result.to_owned(),
            })
        };

        Self {
            decide_allow: decision("decide", "allow"),
            decide_deny: decision("decide", "deny"),
            decide_unavailable: decision("decide", "unavailable"),
            decide_duration: duration("decide"),
            authenticate_access: decision("authenticate", "access"),
            authenticate_deny: decision("authenticate", "deny"),
            authenticate_unavailable: decision("authenticate", "unavailable"),
            authenticate_duration: duration("authenticate"),
            verify_readable: decision("verify", "readable"),
            verify_unreadable: decision("verify", "unreadable"),
            verify_duration: duration("verify"),
            access_hit: cache("hit"),
            access_stale: cache("stale"),
            access_revalidate: cache("revalidate"),
            access_miss: cache("miss"),
        }
    }

    fn decision(&self, stage: &str, result: &str) -> Option<(&Counter, &Histogram)> {
        let counter = match (stage, result) {
            ("decide", "allow") => &self.decide_allow,
            ("decide", "deny") => &self.decide_deny,
            ("decide", "unavailable") => &self.decide_unavailable,
            ("authenticate", "access") => &self.authenticate_access,
            ("authenticate", "deny") => &self.authenticate_deny,
            ("authenticate", "unavailable") => &self.authenticate_unavailable,
            ("verify", "readable") => &self.verify_readable,
            ("verify", "unreadable") => &self.verify_unreadable,
            _ => return None,
        };
        let duration = match stage {
            "decide" => &self.decide_duration,
            "authenticate" => &self.authenticate_duration,
            "verify" => &self.verify_duration,
            _ => return None,
        };
        Some((counter, duration))
    }

    fn cache(&self, cache: &str, result: &str) -> Option<&Counter> {
        match (cache, result) {
            ("access", "hit") => Some(&self.access_hit),
            ("access", "stale") => Some(&self.access_stale),
            ("access", "revalidate") => Some(&self.access_revalidate),
            ("access", "miss") => Some(&self.access_miss),
            _ => None,
        }
    }
}

#[derive(Default)]
struct ReapiLatencyMetrics {
    query_write_status: OnceLock<Histogram>,
    get_capabilities: OnceLock<Histogram>,
    get_action_result: OnceLock<Histogram>,
    update_action_result: OnceLock<Histogram>,
    find_missing_blobs: OnceLock<Histogram>,
    batch_update_blobs: OnceLock<Histogram>,
    batch_read_blobs: OnceLock<Histogram>,
    get_tree: OnceLock<Histogram>,
}

impl ReapiLatencyMetrics {
    fn histogram<'a>(
        &'a self,
        family: &Family<PublicRequestLatencyLabels, Histogram>,
        route: &str,
    ) -> Option<&'a Histogram> {
        let slot = match route {
            "/google.bytestream.ByteStream/QueryWriteStatus" => &self.query_write_status,
            "/build.bazel.remote.execution.v2.Capabilities/GetCapabilities" => {
                &self.get_capabilities
            }
            "/build.bazel.remote.execution.v2.ActionCache/GetActionResult" => {
                &self.get_action_result
            }
            "/build.bazel.remote.execution.v2.ActionCache/UpdateActionResult" => {
                &self.update_action_result
            }
            "/build.bazel.remote.execution.v2.ContentAddressableStorage/FindMissingBlobs" => {
                &self.find_missing_blobs
            }
            "/build.bazel.remote.execution.v2.ContentAddressableStorage/BatchUpdateBlobs" => {
                &self.batch_update_blobs
            }
            "/build.bazel.remote.execution.v2.ContentAddressableStorage/BatchReadBlobs" => {
                &self.batch_read_blobs
            }
            "/build.bazel.remote.execution.v2.ContentAddressableStorage/GetTree" => &self.get_tree,
            _ => return None,
        };
        Some(slot.get_or_init(|| {
            family.get_or_create_owned(&PublicRequestLatencyLabels {
                transport: "grpc".to_owned(),
                route: route.to_owned(),
            })
        }))
    }
}

const HTTP_HOT_ROUTE_COUNT: usize = 11;

#[derive(Default)]
struct HttpRouteHotSlots {
    public_latency: OnceLock<Histogram>,
    status_200: OnceLock<Counter>,
    status_201: OnceLock<Counter>,
    status_204: OnceLock<Counter>,
    status_206: OnceLock<Counter>,
    status_404: OnceLock<Counter>,
}

#[derive(Default)]
struct HttpHotMetrics {
    routes: [HttpRouteHotSlots; HTTP_HOT_ROUTE_COUNT],
}

impl HttpHotMetrics {
    fn route_slot(&self, route: &str) -> Option<(&'static str, &HttpRouteHotSlots)> {
        let (canonical, index) = match route {
            "/api/cache/keyvalue/{cas_id}" => ("/api/cache/keyvalue/{cas_id}", 0),
            "/api/cache/keyvalue" => ("/api/cache/keyvalue", 1),
            "/api/cache/cas/{id}" => ("/api/cache/cas/{id}", 2),
            "/api/cache/module/{id}" => ("/api/cache/module/{id}", 3),
            "/api/cache/module/start" => ("/api/cache/module/start", 4),
            "/api/cache/module/part" => ("/api/cache/module/part", 5),
            "/api/cache/module/complete" => ("/api/cache/module/complete", 6),
            "/api/cache/clean" => ("/api/cache/clean", 7),
            "/api/cache/gradle/{cache_key}" => ("/api/cache/gradle/{cache_key}", 8),
            "/v1/cache/{hash}" => ("/v1/cache/{hash}", 9),
            "/api/metro/cache/{cache_key}" => ("/api/metro/cache/{cache_key}", 10),
            _ => return None,
        };
        Some((canonical, &self.routes[index]))
    }

    fn latency_histogram<'a>(
        &'a self,
        family: &Family<PublicRequestLatencyLabels, Histogram>,
        route: &str,
    ) -> Option<&'a Histogram> {
        let (canonical, slots) = self.route_slot(route)?;
        Some(slots.public_latency.get_or_init(|| {
            family.get_or_create_owned(&PublicRequestLatencyLabels {
                transport: "http".to_owned(),
                route: canonical.to_owned(),
            })
        }))
    }

    fn request_counter<'a>(
        &'a self,
        family: &Family<HttpRequestLabels, Counter>,
        route: &str,
        status: u16,
    ) -> Option<&'a Counter> {
        let (canonical, slots) = self.route_slot(route)?;
        let slot = match status {
            200 => &slots.status_200,
            201 => &slots.status_201,
            204 => &slots.status_204,
            206 => &slots.status_206,
            404 => &slots.status_404,
            _ => return None,
        };
        Some(slot.get_or_init(|| {
            family.get_or_create_owned(&HttpRequestLabels {
                route: Cow::Borrowed(canonical),
                status,
            })
        }))
    }
}

const ARTIFACT_PRODUCER_COUNT: usize = 6;

#[derive(Default)]
struct ProducerHotSlots {
    read_ok: OnceLock<Counter>,
    read_ok_bytes: OnceLock<Counter>,
    read_not_found: OnceLock<Counter>,
    egress_ok_completions: OnceLock<Counter>,
    egress_ok_bytes: OnceLock<Counter>,
    egress_duration: OnceLock<Histogram>,
    egress_throughput: OnceLock<Histogram>,
}

#[derive(Default)]
struct ArtifactHotMetrics {
    producers: [ProducerHotSlots; ARTIFACT_PRODUCER_COUNT],
    serving_accelerated: OnceLock<Counter>,
    serving_mmap: OnceLock<Counter>,
    serving_reader: OnceLock<Counter>,
}

impl ArtifactHotMetrics {
    fn producer_index(producer: ArtifactProducer) -> usize {
        match producer {
            ArtifactProducer::Xcode => 0,
            ArtifactProducer::Gradle => 1,
            ArtifactProducer::Module => 2,
            ArtifactProducer::Reapi => 3,
            ArtifactProducer::Nx => 4,
            ArtifactProducer::Metro => 5,
        }
    }

    fn slots(&self, producer: ArtifactProducer) -> &ProducerHotSlots {
        &self.producers[Self::producer_index(producer)]
    }

    fn serving_path<'a>(
        &'a self,
        family: &Family<ArtifactServingPathLabels, Counter>,
        path: &str,
    ) -> Option<&'a Counter> {
        let (canonical, slot) = match path {
            "accelerated" => ("accelerated", &self.serving_accelerated),
            "mmap" => ("mmap", &self.serving_mmap),
            "reader" => ("reader", &self.serving_reader),
            _ => return None,
        };
        Some(slot.get_or_init(|| {
            family.get_or_create_owned(&ArtifactServingPathLabels {
                path: canonical.to_owned(),
            })
        }))
    }
}

pub struct GrpcWriteAdmissionMetrics {
    decode_rejected: Counter,
    reply_rejected: Counter,
    staging_rejected: Counter,
    capacity_shed: Counter,
}

impl GrpcWriteAdmissionMetrics {
    pub fn record_decode_rejected(&self) {
        self.decode_rejected.inc();
        self.capacity_shed.inc();
    }

    /// A write refused because the floor could not cover its reply, before
    /// anything decoded. Same shed kind as decoding, its own memory action.
    pub fn record_reply_rejected(&self) {
        self.reply_rejected.inc();
        self.capacity_shed.inc();
    }

    pub fn record_staging_rejected(&self) {
        self.staging_rejected.inc();
        self.capacity_shed.inc();
    }
}

impl ResponseStreamReservationMetrics {
    pub fn add(&self, bytes: u64) {
        self.reserved_bytes.inc_by(bytes as i64);
        self.active.inc();
    }

    pub fn remove(&self, bytes: u64) {
        self.reserved_bytes.dec_by(bytes as i64);
        self.active.dec();
    }
}

struct ResponseStreamMetrics {
    reserved_bytes: Family<ResponseStreamProtocolLabels, Gauge>,
    active: Family<ResponseStreamProtocolLabels, Gauge>,
    http: OnceLock<Arc<ResponseStreamReservationMetrics>>,
    bytestream: OnceLock<Arc<ResponseStreamReservationMetrics>>,
}

impl ResponseStreamMetrics {
    fn reservation(&self, protocol: &str) -> Arc<ResponseStreamReservationMetrics> {
        match protocol {
            "http" => self
                .http
                .get_or_init(|| self.resolve_reservation("http"))
                .clone(),
            "bytestream" => self
                .bytestream
                .get_or_init(|| self.resolve_reservation("bytestream"))
                .clone(),
            _ => self.resolve_reservation(protocol),
        }
    }

    fn resolve_reservation(&self, protocol: &str) -> Arc<ResponseStreamReservationMetrics> {
        let labels = ResponseStreamProtocolLabels {
            protocol: protocol.to_owned(),
        };
        Arc::new(ResponseStreamReservationMetrics {
            reserved_bytes: self.reserved_bytes.get_or_create_owned(&labels),
            active: self.active.get_or_create_owned(&labels),
        })
    }
}

impl InflightMetrics {
    pub fn update_http(&self, count: usize) {
        self.http.set(count as i64);
    }

    pub fn update_public_http(&self, count: usize) {
        self.public_http.set(count as i64);
    }

    pub fn update_grpc(&self, count: usize) {
        self.grpc.set(count as i64);
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RolloutMetricsSnapshot {
    pub fd_timeout_count: u64,
    pub peer_connection_failure_count: u64,
}

/// The limits that can refuse a public request, one label value each.
///
/// Every kind is materialised at construction so its series exists from the
/// first scrape, before the node has shed anything. Alert and dashboard
/// queries rely on that: they select the response-stream kind and fall back to
/// counting bare 429s where the series is absent, which is how one query stays
/// correct across a fleet running both the old and new image. If a new pod
/// only published the series after its first shed, that fallback would count
/// its write sheds as read sheds until it happened to shed a read.
pub mod shed_kind {
    pub const RESPONSE_STREAM: &str = "response_stream";
    pub const MULTIPART_UPLOADS: &str = "multipart_uploads";
    pub const MULTIPART_STORAGE: &str = "multipart_storage";
    pub const UPLOAD_MEMORY: &str = "upload_memory";
    pub const TMP_STAGING: &str = "tmp_staging";
    pub const MEMORY_PRESSURE_WRITE: &str = "memory_pressure_write";
    // The remote-execution surface sheds against the same transient budget the
    // HTTP kinds above do, so it belongs in the counter that names which limit
    // refused a request. It carries no HTTP status of its own -- gRPC answers
    // RESOURCE_EXHAUSTED, which is already the retryable code -- so without a
    // kind here a node shedding remote-execution traffic is invisible to the
    // query operators are told to reach for first.
    pub const REAPI_WRITE_DECODE: &str = "reapi_write_decode";
    pub const REAPI_MATERIALIZATION: &str = "reapi_materialization";
    // One request asking for more response bytes than a single response may
    // carry at normal memory pressure. It sheds on an idle pool, so it stays
    // apart from `REAPI_MATERIALIZATION`, which means the pool was full.
    pub const REAPI_REQUEST_BUDGET: &str = "reapi_request_budget";
    // A segment rotation refused because the data volume had less free space
    // than the rotation needs. Counted in the store, so it covers every write
    // surface (HTTP answers 429, gRPC answers INTERNAL). Each one is an
    // upload the client does not retry, so it alerts with the HTTP kinds.
    pub const DISK_FULL: &str = "disk_full";

    pub const ALL: [&str; 10] = [
        RESPONSE_STREAM,
        MULTIPART_UPLOADS,
        MULTIPART_STORAGE,
        UPLOAD_MEMORY,
        TMP_STAGING,
        MEMORY_PRESSURE_WRITE,
        REAPI_WRITE_DECODE,
        REAPI_MATERIALIZATION,
        REAPI_REQUEST_BUDGET,
        DISK_FULL,
    ];
}

fn public_latency_histogram() -> Histogram {
    Histogram::new(exponential_buckets(0.001, 2.0, 16))
}

impl Metrics {
    pub fn new(region: String, tenant_id: String) -> Self {
        let mut registry = Registry::default();
        let rollout_snapshot = Arc::new(RolloutSnapshot::default());

        let http_requests = Family::<HttpRequestLabels, Counter>::default();
        let http_request_duration = Histogram::new(exponential_buckets(0.001, 2.0, 16));
        let internal_backfill_request_duration =
            Family::<InternalBackfillRouteLabels, Histogram>::new_with_constructor(|| {
                Histogram::new(exponential_buckets(0.001, 2.0, 16))
            });
        let backfill_bodies_peer_requests = Family::<BackfillBodiesPeerLabels, Counter>::default();
        let public_request_latency =
            Family::<PublicRequestLatencyLabels, Histogram>::new_with_constructor(
                public_latency_histogram,
            );
        let public_latency_by_transport =
            Family::<PublicTransportLatencyLabels, Histogram>::new_with_constructor(
                public_latency_histogram,
            );
        let public_http_latency =
            public_latency_by_transport.get_or_create_owned(&PublicTransportLatencyLabels {
                transport: "http".to_owned(),
            });
        let public_grpc_latency =
            public_latency_by_transport.get_or_create_owned(&PublicTransportLatencyLabels {
                transport: "grpc".to_owned(),
            });
        let http_exceptions = Family::<HttpExceptionLabels, Counter>::default();
        let artifact_reads = Family::<ArtifactOpLabels, Counter>::default();
        let artifact_serving_paths = Family::<ArtifactServingPathLabels, Counter>::default();
        let artifact_writes = Family::<ArtifactOpLabels, Counter>::default();
        let segment_fsyncs = Counter::default();
        let action_cache_cascade_removed = Counter::default();
        let action_cache_unservable_replica_declined = Counter::default();
        let reapi_chunking_events = Family::<ReapiChunkingEventLabels, Counter>::default();
        let reapi_chunking_bytes = Family::<ReapiChunkingBytesLabels, Counter>::default();
        let reapi_inline_fallbacks = Counter::default();
        let artifact_read_bytes = Family::<ArtifactOpLabels, Counter>::default();
        let artifact_write_bytes = Family::<ArtifactOpLabels, Counter>::default();
        let artifact_write_size_bytes =
            Family::<ArtifactRouteLabels, Histogram>::new_with_constructor(|| {
                Histogram::new(exponential_buckets(4096.0, 2.0, 20))
            });
        let artifact_egress_completions = Family::<ArtifactOpLabels, Counter>::default();
        let artifact_egress_bytes = Family::<ArtifactOpLabels, Counter>::default();
        let artifact_egress_duration =
            Family::<ArtifactRouteLabels, Histogram>::new_with_constructor(|| {
                Histogram::new(exponential_buckets(0.001, 2.0, 16))
            });
        let artifact_egress_throughput =
            Family::<ArtifactRouteLabels, Histogram>::new_with_constructor(|| {
                Histogram::new(exponential_buckets(1024.0, 4.0, 12))
            });
        let segment_refreshes = Family::<SegmentRefreshLabels, Counter>::default();
        let segment_refresh_bytes = Family::<SegmentRefreshLabels, Counter>::default();
        let segment_refresh_duration =
            Family::<SegmentRefreshRouteLabels, Histogram>::new_with_constructor(|| {
                Histogram::new(exponential_buckets(0.001, 2.0, 16))
            });
        let segment_evicted_artifacts = Family::<ArtifactOpLabels, Counter>::default();
        // One hour up to 30 days: below the first bucket the ring is churning
        // artifacts it just stored; the top buckets distinguish rings holding
        // days of history, which is what per-plan retention floors care about.
        let disk_pressure_reclaimed_bytes = Counter::default();
        let segment_shed_age_seconds = Histogram::new([
            3_600.0,
            21_600.0,
            43_200.0,
            86_400.0,
            172_800.0,
            259_200.0,
            604_800.0,
            1_209_600.0,
            2_592_000.0,
        ]);
        let capacity_eviction_reports_dropped = Counter::default();
        let replication_requests = Family::<ReplicationLabels, Counter>::default();
        let replication_request_duration =
            Family::<ReplicationRouteLabels, Histogram>::new_with_constructor(|| {
                Histogram::new(exponential_buckets(0.001, 2.0, 16))
            });
        let replication_apply_results = Family::<ReplicationApplyLabels, Counter>::default();
        let replication_bandwidth_configured_limit_bytes_per_second = Gauge::default();
        let replication_bandwidth_effective_limit_bytes_per_second = Gauge::default();
        let replication_bandwidth_public_latency_target_ms = Gauge::default();
        let multipart_parts = Family::<MultipartLabels, Counter>::default();
        let capacity_sheds = Family::<CapacityShedLabels, Counter>::default();
        for kind in shed_kind::ALL {
            let _ = capacity_sheds.get_or_create(&CapacityShedLabels {
                kind: kind.to_owned(),
            });
        }
        let build_info = Family::<BuildInfoLabels, Gauge>::default();
        let node_info = Family::<NodeInfoLabels, Gauge>::default();
        let node_geo = Family::<NodeGeoLabels, Gauge>::default();
        let file_descriptor_wait =
            Family::<FileDescriptorWaitLabels, Histogram>::new_with_constructor(|| {
                Histogram::new(exponential_buckets(0.0005, 2.0, 16))
            });
        let file_operations = Family::<FileOperationLabels, Counter>::default();
        let file_operation_duration =
            Family::<FileOperationRouteLabels, Histogram>::new_with_constructor(|| {
                Histogram::new(exponential_buckets(0.0005, 2.0, 16))
            });
        let file_operation_bytes = Family::<FileOperationLabels, Counter>::default();
        let file_descriptor_in_use = Gauge::default();
        let file_descriptor_available = Gauge::default();
        let file_descriptor_waiting = Gauge::default();
        let file_descriptor_capacity = Gauge::default();
        let http_inflight_requests = Gauge::default();
        let public_http_inflight_requests = Gauge::default();
        let public_request_latency_ewma_ms = Gauge::default();
        let grpc_inflight_requests = Gauge::default();
        let segment_handles_cached = Gauge::default();
        let segment_handle_cache_capacity = Gauge::default();
        let segment_handle_cache_lookups =
            Family::<SegmentHandleCacheLookupLabels, Counter>::default();
        let segment_handle_evictions = Family::<SegmentHandleEvictionLabels, Counter>::default();
        let manifest_index_entries = Gauge::default();
        let manifest_cache_bytes = Gauge::default();
        let manifest_cache_capacity_bytes = Gauge::default();
        let manifest_cache_lookups = Family::<ManifestCacheLookupLabels, Counter>::default();
        let manifest_cache_admissions = Family::<ManifestCacheAdmissionLabels, Counter>::default();
        let manifest_cache_evictions = Family::<ManifestCacheEvictionLabels, Counter>::default();
        let manifest_index_rebuilds = Family::<ManifestIndexResultLabels, Counter>::default();
        let manifest_index_rebuild_duration = Histogram::new(exponential_buckets(0.0005, 2.0, 16));
        let sync_forward_index_entries = Gauge::default();
        let sync_forward_index_dropped = Counter::default();
        let sync_forward_cursor_lag_entries = Family::<SyncPeerLabels, Gauge>::default();
        let sync_forward_cursor_lag_seconds = Family::<SyncPeerLabels, Gauge>::default();
        let sync_forward_fell_behind = Family::<SyncReasonLabels, Counter>::default();
        let sync_forward_drain_timeout = Counter::default();
        let relaxed_durability_sync_failures = Counter::default();
        let sync_pull_links = Family::<SyncLinkLabels, Gauge>::default();
        let region_sync_last_success_age_seconds = Family::<SyncRegionLabels, Gauge>::default();
        let region_watermark_age_seconds = Family::<SyncRegionLabels, Gauge>::default();
        let region_sync_lag_seconds = Family::<SyncRegionLabels, Gauge>::default();
        let region_listing_bound_lag_seconds = Gauge::default();
        let region_sync_entries_listed = Family::<SyncRegionLabels, Counter>::default();
        let region_sync_bytes_fetched = Family::<SyncRegionLabels, Counter>::default();
        let migration_bridge_armed = Gauge::default();
        let migration_bridge_ready = Gauge::default();
        let migration_bridge_last_proof_age_seconds = Gauge::default();
        let migration_reproof_failures = Counter::default();
        let region_sync_last_cycle_duration_seconds = Family::<SyncRegionLabels, Gauge>::default();
        let peer_clock_skew_seconds = Family::<SyncPeerLabels, Gauge>::default();
        let gateway_role = Family::<GatewayRoleLabels, Gauge>::default();
        let gateway_role_changes = Counter::default();
        let multipart_uploads = Gauge::default();
        let multipart_upload_capacity = Gauge::default();
        let multipart_upload_waiters = Gauge::default();
        let multipart_upload_admissions = Family::<MultipartAdmissionLabels, Counter>::default();
        let multipart_upload_admission_duration =
            Histogram::new(exponential_buckets(0.001, 2.0, 14));
        let tmp_dir_bytes = Gauge::default();
        let data_dir_bytes = Family::<DataDirComponentLabels, Gauge>::default();
        let discovered_peer_nodes = Gauge::default();
        let backfill_horizon_age_ms = Gauge::default();
        let backfill_listing_pages = Counter::default();
        let backfill_listed_tuples = Family::<BackfillDecisionLabels, Counter>::default();
        let backfill_bodies = Family::<BackfillBodyOutcomeLabels, Counter>::default();
        let backfill_applied_bytes = Counter::default();
        let backfill_retry_backoffs = Family::<BackfillRetryLabels, Counter>::default();
        let backfill_pass_listed_tuples = Family::<BackfillPassPeerLabels, Gauge>::default();
        let backfill_pass_resolved_tuples = Family::<BackfillPassPeerLabels, Gauge>::default();
        let backfill_pass_events = Family::<BackfillPassEventLabels, Counter>::default();
        let backfill_ring_fullness_percent = Gauge::default();
        let analytics_events = Family::<AnalyticsLabels, Counter>::default();
        let analytics_batches = Family::<AnalyticsLabels, Counter>::default();
        let analytics_batch_duration =
            Family::<AnalyticsRouteLabels, Histogram>::new_with_constructor(|| {
                Histogram::new(exponential_buckets(0.001, 2.0, 16))
            });
        let analytics_queue_depth = Gauge::default();
        let analytics_queue_capacity = Gauge::default();
        let analytics_outbox_depth_entries = Gauge::default();
        let analytics_circuit_state = Family::<AnalyticsRouteLabels, Gauge>::default();
        let analytics_circuit_transitions =
            Family::<AnalyticsCircuitTransitionLabels, Counter>::default();
        let segment_generation_counts = Family::<SegmentGenerationLabels, Gauge>::default();
        let auth_decisions = Family::<AuthDecisionLabels, Counter>::default();
        let auth_decision_duration =
            Family::<AuthDecisionStageLabels, Histogram>::new_with_constructor(|| {
                Histogram::new(exponential_buckets(0.0005, 2.0, 16))
            });
        let auth_cache = Family::<AuthCacheLabels, Counter>::default();
        let auth_hot = Arc::new(AuthHotMetrics::new(
            &auth_decisions,
            &auth_decision_duration,
            &auth_cache,
        ));
        let auth_backend_requests = Family::<AuthBackendLabels, Counter>::default();
        let auth_backend_duration =
            Family::<AuthBackendRouteLabels, Histogram>::new_with_constructor(|| {
                Histogram::new(exponential_buckets(0.001, 2.0, 16))
            });
        let process_resident_memory_bytes = Gauge::default();
        let process_resident_anon_bytes = Gauge::default();
        let process_resident_file_bytes = Gauge::default();
        let process_virtual_memory_bytes = Gauge::default();
        let container_memory_current_bytes = Gauge::default();
        let container_memory_pressure_bytes = Gauge::default();
        let container_memory_working_set_bytes = Gauge::default();
        let container_memory_limit_bytes = Gauge::default();
        let container_memory_anon_bytes = Gauge::default();
        let container_memory_file_bytes = Gauge::default();
        let container_memory_kernel_bytes = Gauge::default();
        let container_memory_slab_reclaimable_bytes = Gauge::default();
        let container_memory_slab_unreclaimable_bytes = Gauge::default();
        let container_memory_inactive_file_bytes = Gauge::default();
        let container_memory_reclaimable_inactive_file_bytes = Gauge::default();
        let container_memory_shmem_bytes = Gauge::default();
        let container_memory_file_dirty_bytes = Gauge::default();
        let container_memory_file_writeback_bytes = Gauge::default();
        let container_memory_max_events = Gauge::default();
        let container_memory_oom_events = Gauge::default();
        let container_memory_oom_kill_events = Gauge::default();
        let container_memory_workingset_refault_file = Gauge::default();
        let jemalloc_allocated_bytes = Gauge::default();
        let jemalloc_resident_bytes = Gauge::default();
        let jemalloc_retained_bytes = Gauge::default();
        let rocksdb_block_cache_usage_bytes = Gauge::default();
        let rocksdb_block_cache_pinned_usage_bytes = Gauge::default();
        let rocksdb_block_cache_capacity_bytes = Gauge::default();
        let rocksdb_write_buffer_usage_bytes = Gauge::default();
        let rocksdb_write_buffer_capacity_bytes = Gauge::default();
        let memory_pressure_state = Gauge::default();
        let memory_soft_limit_bytes = Gauge::default();
        let memory_hard_limit_bytes = Gauge::default();
        let memory_protection_min_bytes = Gauge::default();
        let memory_protection_low_bytes = Gauge::default();
        let memory_transient_reserved_bytes = Gauge::default();
        let memory_transient_capacity_bytes = Gauge::default();
        let memory_elastic_transient_capacity_bytes = Gauge::default();
        let memory_elastic_transient_reserved_bytes = Gauge::default();
        let foreground_memory_waiters = Gauge::default();
        let response_stream_pool_capacity_bytes = Gauge::default();
        let response_stream_foreground_pool_capacity_bytes = Gauge::default();
        let response_stream_degraded_slots = Gauge::default();
        let response_stream_reserved_bytes =
            Family::<ResponseStreamProtocolLabels, Gauge>::default();
        let response_stream_active = Family::<ResponseStreamProtocolLabels, Gauge>::default();
        let response_stream = Arc::new(ResponseStreamMetrics {
            reserved_bytes: response_stream_reserved_bytes.clone(),
            active: response_stream_active.clone(),
            http: OnceLock::new(),
            bytestream: OnceLock::new(),
        });
        let response_stream_waiters = Family::<ResponseStreamProtocolLabels, Gauge>::default();
        let response_stream_admissions =
            Family::<ResponseStreamAdmissionLabels, Counter>::default();
        let response_stream_wait_duration =
            Family::<ResponseStreamProtocolLabels, Histogram>::new_with_constructor(|| {
                Histogram::new(exponential_buckets(0.001, 2.0, 14))
            });
        let reapi_ok_labels = ArtifactOpLabels {
            producer: "reapi".to_owned(),
            result: "ok".to_owned(),
        };
        let bytestream_labels = ResponseStreamProtocolLabels {
            protocol: "bytestream".to_owned(),
        };
        let http_labels = ResponseStreamProtocolLabels {
            protocol: "http".to_owned(),
        };
        let hot_read = Arc::new(HotReadMetrics {
            reapi_ok_reads: artifact_reads.get_or_create_owned(&reapi_ok_labels),
            reapi_ok_read_bytes: artifact_read_bytes.get_or_create_owned(&reapi_ok_labels),
            streaming_serves: artifact_serving_paths.get_or_create_owned(
                &ArtifactServingPathLabels {
                    path: "streaming".to_owned(),
                },
            ),
            segment_handle_hits: segment_handle_cache_lookups.get_or_create_owned(
                &SegmentHandleCacheLookupLabels {
                    result: "hit".to_owned(),
                },
            ),
            manifest_hits: manifest_cache_lookups.get_or_create_owned(&ManifestCacheLookupLabels {
                result: "hit".to_owned(),
            }),
            http_immediate_admissions: response_stream_admissions.get_or_create_owned(
                &ResponseStreamAdmissionLabels {
                    protocol: "http".to_owned(),
                    outcome: "immediate".to_owned(),
                },
            ),
            http_elastic_admissions: response_stream_admissions.get_or_create_owned(
                &ResponseStreamAdmissionLabels {
                    protocol: "http".to_owned(),
                    outcome: "elastic".to_owned(),
                },
            ),
            http_wait_duration: response_stream_wait_duration.get_or_create_owned(&http_labels),
            http_waiters: response_stream_waiters.get_or_create_owned(&http_labels),
            bytestream_immediate_admissions: response_stream_admissions.get_or_create_owned(
                &ResponseStreamAdmissionLabels {
                    protocol: "bytestream".to_owned(),
                    outcome: "immediate".to_owned(),
                },
            ),
            bytestream_elastic_admissions: response_stream_admissions.get_or_create_owned(
                &ResponseStreamAdmissionLabels {
                    protocol: "bytestream".to_owned(),
                    outcome: "elastic".to_owned(),
                },
            ),
            bytestream_wait_duration: response_stream_wait_duration
                .get_or_create_owned(&bytestream_labels),
            bytestream_waiters: response_stream_waiters.get_or_create_owned(&bytestream_labels),
            bytestream_public_latency: public_request_latency.get_or_create_owned(
                &PublicRequestLatencyLabels {
                    transport: "grpc".to_owned(),
                    route: "/google.bytestream.ByteStream/Read".to_owned(),
                },
            ),
        });
        let hot_write = Arc::new(HotWriteMetrics {
            reapi_ok_writes: artifact_writes.get_or_create_owned(&reapi_ok_labels),
            reapi_ok_write_bytes: artifact_write_bytes.get_or_create_owned(&reapi_ok_labels),
            reapi_damped_writes: artifact_writes.get_or_create_owned(&ArtifactOpLabels {
                producer: "reapi".to_owned(),
                result: "damped".to_owned(),
            }),
            reapi_write_size_bytes: artifact_write_size_bytes.get_or_create_owned(
                &ArtifactRouteLabels {
                    producer: "reapi".to_owned(),
                },
            ),
            bytestream_public_latency: public_request_latency.get_or_create_owned(
                &PublicRequestLatencyLabels {
                    transport: "grpc".to_owned(),
                    route: "/google.bytestream.ByteStream/Write".to_owned(),
                },
            ),
        });
        let memory_pressure_transitions =
            Family::<MemoryPressureTransitionLabels, Counter>::default();
        let background_work_paused = Family::<BackgroundWorkerLabels, Gauge>::default();
        let memory_actions = Family::<MemoryActionLabels, Counter>::default();
        let memory_action_bytes = Family::<MemoryActionLabels, Counter>::default();
        let grpc_write_admission = Arc::new(GrpcWriteAdmissionMetrics {
            decode_rejected: memory_actions.get_or_create_owned(&MemoryActionLabels {
                action: "grpc_write_decode_admission_rejected".to_owned(),
            }),
            reply_rejected: memory_actions.get_or_create_owned(&MemoryActionLabels {
                action: "grpc_write_reply_admission_rejected".to_owned(),
            }),
            staging_rejected: memory_actions.get_or_create_owned(&MemoryActionLabels {
                action: "bytestream_staging_admission_rejected".to_owned(),
            }),
            capacity_shed: capacity_sheds.get_or_create_owned(&CapacityShedLabels {
                kind: shed_kind::REAPI_WRITE_DECODE.to_owned(),
            }),
        });
        let snapshot_cache_bytes = Gauge::default();
        let snapshot_cache_capacity_bytes = Gauge::default();
        let snapshot_cache_namespaces = Gauge::default();
        let snapshot_cache_entries = Gauge::default();
        let snapshot_cache_nodes = Gauge::default();
        let snapshot_cache_served_full_bytes = Gauge::default();
        let traffic_state = Gauge::default();
        let ready_state = Gauge::default();
        let drain_state = Gauge::default();
        let membership_generation = Gauge::default();
        let membership_peer_changes = Family::<MembershipChangeLabels, Counter>::default();
        let initial_discovery_completed = Gauge::default();
        let writer_lock_owned = Gauge::default();
        let writer_lock_acquire_failures = Counter::default();
        let startup_recovery_phase = Gauge::default();
        let startup_recovery_last_progress_timestamp_seconds = Gauge::default();
        let startup_recovery_completed_pages = Gauge::default();
        let startup_recovery_committed_batches = Gauge::default();

        let mmap_partial_page_exemptions = Counter::default();
        let promotion_queue_depth = Gauge::default();
        let promotion_failures = Counter::default();
        let peer_connection_failures = Counter::default();
        let peer_dial_refusals = Family::<PeerDialRefusalLabels, Counter>::default();
        let promotion_drops = Family::<RefreshTriggerLabels, Counter>::default();
        let process_start_time_seconds = Gauge::<i64>::default();
        process_start_time_seconds.set(
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs() as i64,
        );

        registry.register(
            "kura_http_requests_total",
            "HTTP requests by route and status code",
            http_requests.clone(),
        );
        registry.register(
            "kura_http_request_duration_seconds",
            "Public HTTP request latency excluding probes and internal endpoints",
            http_request_duration.clone(),
        );
        registry.register(
            "kura_internal_backfill_http_request_duration_seconds",
            "Internal backfill HTTP request latency by route",
            internal_backfill_request_duration.clone(),
        );
        registry.register(
            "kura_backfill_bodies_peer_requests_total",
            "Backfill bodies requests by peer identity and outcome",
            backfill_bodies_peer_requests.clone(),
        );
        registry.register(
            "kura_public_request_latency_seconds",
            "Time to first response byte for public cache requests by transport and route, used to gauge responsiveness and plan sharding",
            public_request_latency.clone(),
        );
        registry.register(
            "kura_public_request_latency_by_transport_seconds",
            "Time to first response byte for public cache requests by transport",
            public_latency_by_transport.clone(),
        );
        registry.register(
            "kura_http_exceptions_total",
            "HTTP exceptions by route and class",
            http_exceptions.clone(),
        );
        registry.register(
            "kura_artifact_reads_total",
            "Artifact reads by producer and result",
            artifact_reads.clone(),
        );
        registry.register(
            "kura_artifact_writes_total",
            "Artifact writes by producer and result",
            artifact_writes.clone(),
        );
        registry.register(
            "kura_segment_fsyncs_total",
            "Segment durability fsyncs (group-commit + rotation); compare its rate to kura_artifact_writes_total to see fsync batching under concurrent writes",
            segment_fsyncs.clone(),
        );
        registry.register(
            "kura_action_cache_cascade_removed_total",
            "Action-cache entries removed by the eviction cascade when a blob they reference was evicted",
            action_cache_cascade_removed.clone(),
        );
        registry.register(
            "kura_action_cache_unservable_replica_declined_total",
            "Replicated action-cache entries declined because this node lacks a blob they reference while it holds every blob of its own entry",
            action_cache_unservable_replica_declined.clone(),
        );
        registry.register(
            "kura_reapi_chunking_events_total",
            "Content-defined chunking events by operation and bounded outcome",
            reapi_chunking_events.clone(),
        );
        registry.register(
            "kura_reapi_inline_fallbacks_total",
            "Optional output files left un-inlined because response materialization admission was refused",
            reapi_inline_fallbacks.clone(),
        );
        registry.register(
            "kura_reapi_chunking_bytes_total",
            "Content-defined chunking bytes by logical or recipe representation",
            reapi_chunking_bytes.clone(),
        );
        registry.register(
            "kura_artifact_read_bytes_total",
            "Artifact read throughput by producer and result",
            artifact_read_bytes.clone(),
        );
        registry.register(
            "kura_artifact_write_bytes_total",
            "Artifact write throughput by producer and result",
            artifact_write_bytes.clone(),
        );
        registry.register(
            "kura_artifact_write_size_bytes",
            "Size of each stored artifact by producer. For producer=\"module\" this is the per-upload payload that stages to the tmp dir, so its upper quantiles size the staging reserve and the TmpBudget::try_reserve floor",
            artifact_write_size_bytes.clone(),
        );
        registry.register(
            "kura_artifact_egress_completions_total",
            "Artifact response body stream completions by producer and result",
            artifact_egress_completions.clone(),
        );
        registry.register(
            "kura_artifact_egress_bytes_total",
            "Bytes yielded by artifact response body streams by producer and result",
            artifact_egress_bytes.clone(),
        );
        registry.register(
            "kura_artifact_egress_duration_seconds",
            "Time from artifact response body creation until stream completion, error, or drop",
            artifact_egress_duration.clone(),
        );
        registry.register(
            "kura_artifact_egress_throughput_bytes_per_second",
            "Achieved per-response artifact egress throughput in bytes per second, used to detect bandwidth saturation and plan sharding",
            artifact_egress_throughput.clone(),
        );
        registry.register(
            "kura_artifact_serving_paths_total",
            "Artifact responses selected by serving implementation",
            artifact_serving_paths.clone(),
        );
        registry.register(
            "kura_segment_refreshes_total",
            "Segment refreshes by producer, result, and the trigger that drove them",
            segment_refreshes.clone(),
        );
        registry.register(
            "kura_segment_refresh_bytes_total",
            "Bytes copied while refreshing artifacts out of old segments, by trigger",
            segment_refresh_bytes.clone(),
        );
        registry.register(
            "kura_segment_refresh_duration_seconds",
            "Time spent refreshing artifacts out of old segments, by trigger",
            segment_refresh_duration.clone(),
        );
        registry.register(
            "kura_segment_evicted_artifacts_total",
            "Artifacts removed when old segments are evicted",
            segment_evicted_artifacts.clone(),
        );
        registry.register(
            "kura_disk_pressure_reclaimed_bytes_total",
            "Segment bytes unlinked by quota pressure reclamation",
            disk_pressure_reclaimed_bytes.clone(),
        );
        registry.register(
            "kura_segment_shed_age_seconds",
            "Age of the youngest content in a segment evicted by ring rotation, i.e. how soon after being written an artifact can be shed under size pressure",
            segment_shed_age_seconds.clone(),
        );
        registry.register(
            "kura_capacity_eviction_reports_dropped_total",
            "Capacity-eviction reports dropped because the pending queue for the usage reporter was full",
            capacity_eviction_reports_dropped.clone(),
        );
        registry.register(
            "kura_replication_requests_total",
            "Peer replication requests by target, operation, and result",
            replication_requests.clone(),
        );
        registry.register(
            "kura_replication_request_duration_seconds",
            "Peer replication request latency by target and operation",
            replication_request_duration.clone(),
        );
        registry.register(
            "kura_replication_apply_results_total",
            "Apply outcomes for replicated artifacts and namespace deletes received from peers",
            replication_apply_results.clone(),
        );
        registry.register(
            "kura_replication_bandwidth_configured_limit_bytes_per_second",
            "Configured aggregate byte-per-second ceiling for peer artifact body transfers where 0 disables throttling",
            replication_bandwidth_configured_limit_bytes_per_second.clone(),
        );
        registry.register(
            "kura_replication_bandwidth_effective_limit_bytes_per_second",
            "Current aggregate byte-per-second limit for peer artifact body transfers after public-load adaptation",
            replication_bandwidth_effective_limit_bytes_per_second.clone(),
        );
        registry.register(
            "kura_replication_bandwidth_public_latency_target_ms",
            "Public request latency target in milliseconds used to adapt peer artifact body bandwidth",
            replication_bandwidth_public_latency_target_ms.clone(),
        );
        registry.register(
            "kura_multipart_parts_total",
            "Multipart part uploads by result",
            multipart_parts.clone(),
        );
        registry.register(
            "kura_capacity_sheds_total",
            "Public requests shed for capacity, by which limit refused them",
            capacity_sheds.clone(),
        );
        registry.register(
            "kura_build_info",
            "Kura build information",
            build_info.clone(),
        );
        registry.register(
            "kura_node_info",
            "Node info labels for each Kura region",
            node_info.clone(),
        );
        registry.register(
            "kura_node_geo_info",
            "Node geographic labels for each Kura region",
            node_geo.clone(),
        );
        registry.register(
            "kura_file_descriptor_wait_seconds",
            "Time spent waiting to acquire a file descriptor permit",
            file_descriptor_wait.clone(),
        );
        registry.register(
            "kura_file_operations_total",
            "File operations by name and result",
            file_operations.clone(),
        );
        registry.register(
            "kura_file_operation_duration_seconds",
            "File operation latency by operation",
            file_operation_duration.clone(),
        );
        registry.register(
            "kura_file_operation_bytes_total",
            "Bytes transferred by file operation and result",
            file_operation_bytes.clone(),
        );
        registry.register(
            "kura_file_descriptor_in_use",
            "File descriptor permits currently checked out",
            file_descriptor_in_use.clone(),
        );
        registry.register(
            "kura_file_descriptor_available",
            "File descriptor permits currently available",
            file_descriptor_available.clone(),
        );
        registry.register(
            "kura_file_descriptor_waiting",
            "Requests waiting on a file descriptor permit",
            file_descriptor_waiting.clone(),
        );
        registry.register(
            "kura_file_descriptor_capacity",
            "Configured file descriptor permit capacity",
            file_descriptor_capacity.clone(),
        );
        registry.register(
            "kura_http_inflight_requests",
            "HTTP requests currently in flight across public and internal listeners",
            http_inflight_requests.clone(),
        );
        registry.register(
            "kura_public_http_inflight_requests",
            "Public non-probe HTTP requests currently in flight",
            public_http_inflight_requests.clone(),
        );
        registry.register(
            "kura_public_request_latency_ewma_ms",
            "EWMA of completed public HTTP and gRPC request latency in milliseconds used by peer sync bandwidth adaptation",
            public_request_latency_ewma_ms.clone(),
        );
        registry.register(
            "kura_grpc_inflight_requests",
            "gRPC requests currently in flight",
            grpc_inflight_requests.clone(),
        );
        registry.register(
            "kura_segment_handles_cached",
            "Long-lived segment file handles cached for offset-based reads",
            segment_handles_cached.clone(),
        );
        registry.register(
            "kura_segment_handle_cache_capacity",
            "Configured maximum number of long-lived segment handles cached in memory",
            segment_handle_cache_capacity.clone(),
        );
        registry.register(
            "kura_segment_handle_cache_lookups_total",
            "Segment handle cache lookups by result",
            segment_handle_cache_lookups.clone(),
        );
        registry.register(
            "kura_segment_handle_evictions_total",
            "Segment handle cache evictions by reason",
            segment_handle_evictions.clone(),
        );
        registry.register(
            "kura_manifest_index_entries",
            "Warm in-memory manifest index entries currently loaded",
            manifest_index_entries.clone(),
        );
        registry.register(
            "kura_manifest_cache_bytes",
            "Approximate bytes retained by the in-memory manifest cache",
            manifest_cache_bytes.clone(),
        );
        registry.register(
            "kura_manifest_cache_capacity_bytes",
            "Configured byte budget for the in-memory manifest cache",
            manifest_cache_capacity_bytes.clone(),
        );
        registry.register(
            "kura_manifest_cache_lookups_total",
            "Manifest cache lookups by result",
            manifest_cache_lookups.clone(),
        );
        registry.register(
            "kura_manifest_cache_admissions_total",
            "Manifest cache admissions by result",
            manifest_cache_admissions.clone(),
        );
        registry.register(
            "kura_manifest_cache_evictions_total",
            "Manifest cache evictions by reason",
            manifest_cache_evictions.clone(),
        );
        registry.register(
            "kura_manifest_index_rebuilds_total",
            "Manifest index rebuild attempts by result",
            manifest_index_rebuilds.clone(),
        );
        registry.register(
            "kura_manifest_index_rebuild_duration_seconds",
            "Time spent rebuilding the warm in-memory manifest index from RocksDB",
            manifest_index_rebuild_duration.clone(),
        );
        registry.register(
            "kura_sync_forward_index_entries",
            "Arrival-feed rows retained between the trim floor and the head",
            sync_forward_index_entries.clone(),
        );
        registry.register(
            "kura_sync_forward_index_dropped_total",
            "Arrival-feed rows dropped at the cap before a sibling read them",
            sync_forward_index_dropped.clone(),
        );
        registry.register(
            "kura_sync_forward_cursor_lag_entries",
            "Feed rows between this node's cursor and the sibling's head",
            sync_forward_cursor_lag_entries.clone(),
        );
        registry.register(
            "kura_sync_forward_cursor_lag_seconds",
            "Age of the newest feed row this node applied from the sibling",
            sync_forward_cursor_lag_seconds.clone(),
        );
        registry.register(
            "kura_sync_forward_fell_behind_total",
            "Forward reads answered 410 by the sibling, by reason",
            sync_forward_fell_behind.clone(),
        );
        registry.register(
            "kura_sync_forward_drain_timeout_total",
            "Shutdowns that exited before the sibling's cursor reached the head",
            sync_forward_drain_timeout.clone(),
        );
        registry.register(
            "kura_relaxed_durability_sync_failures_total",
            "Periodic relaxed-durability syncs that failed",
            relaxed_durability_sync_failures.clone(),
        );
        registry.register(
            "kura_sync_pull_links",
            "Pull links this node keeps open, by link kind",
            sync_pull_links.clone(),
        );
        registry.register(
            "kura_region_sync_last_success_age_seconds",
            "Seconds since the last successful forward read from a remote region",
            region_sync_last_success_age_seconds.clone(),
        );
        registry.register(
            "kura_region_watermark_age_seconds",
            "Age of the region watermark, by origin region",
            region_watermark_age_seconds.clone(),
        );
        registry.register(
            "kura_region_sync_lag_seconds",
            "Seconds between the newest version the remote gateway lists for its region and the newest version applied from it, by origin region",
            region_sync_lag_seconds.clone(),
        );
        registry.register(
            "kura_region_listing_bound_lag_seconds",
            "Seconds between now and the newest version_ms this node serves to an ascending region read, saturating at 86400 when the listing is bounded whole",
            region_listing_bound_lag_seconds.clone(),
        );
        registry.register(
            "kura_region_sync_entries_listed_total",
            "Entries listed by forward region reads, by origin region",
            region_sync_entries_listed.clone(),
        );
        registry.register(
            "kura_region_sync_bytes_fetched_total",
            "Bytes fetched by region sync, by origin region",
            region_sync_bytes_fetched.clone(),
        );
        registry.register(
            "kura_migration_bridge_armed",
            "Whether a storage-migration write bridge is armed on this source (1) or not (0)",
            migration_bridge_armed.clone(),
        );
        registry.register(
            "kura_migration_bridge_ready",
            "Whether the storage-migration bridge has proven every write since its feed pin on its current destination process",
            migration_bridge_ready.clone(),
        );
        registry.register(
            "kura_migration_bridge_last_proof_age_seconds",
            "Seconds since an armed storage-migration bridge last proved the feed on its destination; 0 while unarmed",
            migration_bridge_last_proof_age_seconds.clone(),
        );
        registry.register(
            "kura_migration_reproof_failures_total",
            "Failed attempts to re-prove a rebound storage-migration destination",
            migration_reproof_failures.clone(),
        );
        registry.register(
            "kura_region_sync_last_cycle_duration_seconds",
            "Duration of the last completed backward pass over a remote region",
            region_sync_last_cycle_duration_seconds.clone(),
        );
        registry.register(
            "kura_peer_clock_skew_seconds",
            "Peer clock minus local clock, from listing responses",
            peer_clock_skew_seconds.clone(),
        );
        registry.register(
            "kura_gateway_role",
            "Whether this node holds its region's gateway role",
            gateway_role.clone(),
        );
        registry.register(
            "kura_gateway_role_changes_total",
            "Gateway role transitions on this node",
            gateway_role_changes.clone(),
        );
        registry.register(
            "kura_multipart_uploads",
            "Multipart upload slots currently occupied",
            multipart_uploads.clone(),
        );
        registry.register(
            "kura_multipart_upload_capacity",
            "Current multipart upload admission limit",
            multipart_upload_capacity.clone(),
        );
        registry.register(
            "kura_multipart_upload_waiters",
            "Multipart starts queued for a session slot",
            multipart_upload_waiters.clone(),
        );
        registry.register(
            "kura_multipart_upload_admissions_total",
            "Multipart session admission outcomes",
            multipart_upload_admissions.clone(),
        );
        registry.register(
            "kura_multipart_upload_admission_duration_seconds",
            "Time spent admitting multipart sessions",
            multipart_upload_admission_duration.clone(),
        );
        registry.register(
            "kura_tmp_dir_bytes",
            "Bytes currently held under the staging tmp directory",
            tmp_dir_bytes.clone(),
        );
        registry.register(
            "kura_data_dir_bytes",
            "Bytes allocated on the data volume by component (ring_segments, retired_segments, rocksdb, multipart, blobs, tmp, other)",
            data_dir_bytes.clone(),
        );
        registry.register(
            "kura_discovered_peer_nodes",
            "Peer nodes currently discovered through health checks and DNS",
            discovered_peer_nodes.clone(),
        );
        registry.register(
            "kura_backfill_horizon_age_ms",
            "Milliseconds between the current wall clock and the node's backfill horizon version",
            backfill_horizon_age_ms.clone(),
        );
        registry.register(
            "kura_backfill_listing_pages_total",
            "Backfill listing pages fetched from peers",
            backfill_listing_pages.clone(),
        );
        registry.register(
            "kura_backfill_listed_tuples_total",
            "Backfill tuples listed from peers by local decision",
            backfill_listed_tuples.clone(),
        );
        registry.register(
            "kura_backfill_bodies_total",
            "Backfill body fetch resolutions by outcome",
            backfill_bodies.clone(),
        );
        registry.register(
            "kura_backfill_applied_bytes_total",
            "Body bytes applied by backfill passes",
            backfill_applied_bytes.clone(),
        );
        registry.register(
            "kura_backfill_retry_backoffs_total",
            "Backfill request retry backoffs by retryable class",
            backfill_retry_backoffs.clone(),
        );
        registry.register(
            "kura_backfill_pass_listed_tuples",
            "Tuples listed so far by the in-flight backfill pass for the peer",
            backfill_pass_listed_tuples.clone(),
        );
        registry.register(
            "kura_backfill_pass_resolved_tuples",
            "Tuples resolved so far by the in-flight backfill pass for the peer",
            backfill_pass_resolved_tuples.clone(),
        );
        registry.register(
            "kura_backfill_pass_events_total",
            "Backfill pass scheduler events by type",
            backfill_pass_events.clone(),
        );
        registry.register(
            "kura_backfill_ring_fullness_percent",
            "Segment count as a percentage of the segment ring's desired total",
            backfill_ring_fullness_percent.clone(),
        );
        registry.register(
            "kura_analytics_events_total",
            "Analytics events by pipeline and result",
            analytics_events.clone(),
        );
        registry.register(
            "kura_analytics_batches_total",
            "Analytics webhook batch sends by pipeline and result",
            analytics_batches.clone(),
        );
        registry.register(
            "kura_analytics_batch_duration_seconds",
            "Analytics webhook batch latency by pipeline",
            analytics_batch_duration.clone(),
        );
        registry.register(
            "kura_analytics_queue_depth",
            "Pending analytics events currently buffered in memory",
            analytics_queue_depth.clone(),
        );
        registry.register(
            "kura_analytics_queue_capacity",
            "Configured capacity of the in-memory analytics queue",
            analytics_queue_capacity.clone(),
        );
        registry.register(
            "kura_analytics_outbox_depth_entries",
            "Analytics-outbox RocksDB column family entry count. Empty for the life of the release that declares the column family; goes non-zero when the follow-up producer PR routes cache analytics through it.",
            analytics_outbox_depth_entries.clone(),
        );
        registry.register(
            "kura_analytics_circuit_state",
            "Analytics circuit breaker state where 0=closed, 1=open, 2=half_open",
            analytics_circuit_state.clone(),
        );
        registry.register(
            "kura_analytics_circuit_transitions_total",
            "Analytics circuit breaker transitions by pipeline",
            analytics_circuit_transitions.clone(),
        );
        registry.register(
            "kura_segment_generation_count",
            "Segments currently tracked by generation",
            segment_generation_counts.clone(),
        );
        registry.register(
            "kura_auth_decisions_total",
            "Authorization decisions by stage and result",
            auth_decisions.clone(),
        );
        registry.register(
            "kura_auth_decision_duration_seconds",
            "Authorization decision latency by stage",
            auth_decision_duration.clone(),
        );
        registry.register(
            "kura_auth_cache_total",
            "Authorization cache lookups by cache and result",
            auth_cache.clone(),
        );
        registry.register(
            "kura_auth_backend_requests_total",
            "Authentication backend requests by route, result, status class, and error kind",
            auth_backend_requests.clone(),
        );
        registry.register(
            "kura_auth_backend_request_duration_seconds",
            "Authentication backend request latency by route",
            auth_backend_duration.clone(),
        );
        registry.register(
            "kura_process_resident_memory_bytes",
            "Process resident memory size in bytes",
            process_resident_memory_bytes.clone(),
        );
        registry.register(
            "kura_process_resident_anon_bytes",
            "Anonymous resident memory in bytes (RssAnon from /proc/self/status): private pages such as heap and stacks",
            process_resident_anon_bytes.clone(),
        );
        registry.register(
            "kura_process_resident_file_bytes",
            "File-backed resident memory in bytes (RssFile from /proc/self/status): resident pages backed by mapped files, such as mmap'd segments and the executable",
            process_resident_file_bytes.clone(),
        );
        registry.register(
            "kura_process_virtual_memory_bytes",
            "Process virtual memory size in bytes",
            process_virtual_memory_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_current_bytes",
            "Total memory currently charged to the container control group",
            container_memory_current_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_pressure_bytes",
            "Container memory charge excluding clean file-backed cache",
            container_memory_pressure_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_working_set_bytes",
            "Estimated container control group memory charge excluding reclaimable inactive file-backed pages",
            container_memory_working_set_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_limit_bytes",
            "Memory limit enforced by the container control group",
            container_memory_limit_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_anon_bytes",
            "Anonymous memory charged to the container control group",
            container_memory_anon_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_file_bytes",
            "File-backed memory charged to the container control group",
            container_memory_file_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_kernel_bytes",
            "Kernel memory charged to the container control group",
            container_memory_kernel_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_slab_reclaimable_bytes",
            "Reclaimable slab memory charged to the container control group",
            container_memory_slab_reclaimable_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_slab_unreclaimable_bytes",
            "Unreclaimable slab memory charged to the container control group",
            container_memory_slab_unreclaimable_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_inactive_file_bytes",
            "Inactive file-backed memory charged to the container control group",
            container_memory_inactive_file_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_reclaimable_inactive_file_bytes",
            "Inactive file-backed memory treated as safely reclaimable by pressure accounting",
            container_memory_reclaimable_inactive_file_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_shmem_bytes",
            "Shared memory charged to the container control group",
            container_memory_shmem_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_file_dirty_bytes",
            "Dirty file-backed memory charged to the container control group",
            container_memory_file_dirty_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_file_writeback_bytes",
            "File-backed memory under writeback in the container control group",
            container_memory_file_writeback_bytes.clone(),
        );
        registry.register(
            "kura_container_memory_max_events",
            "Allocation attempts that reached the container control group memory limit",
            container_memory_max_events.clone(),
        );
        registry.register(
            "kura_container_memory_oom_events",
            "Out-of-memory events reported by the container control group",
            container_memory_oom_events.clone(),
        );
        registry.register(
            "kura_container_memory_oom_kill_events",
            "Out-of-memory kills reported by the container control group",
            container_memory_oom_kill_events.clone(),
        );
        registry.register(
            "kura_container_memory_workingset_refault_file",
            "File-backed working-set refaults reported by the container control group",
            container_memory_workingset_refault_file.clone(),
        );
        registry.register(
            "kura_jemalloc_allocated_bytes",
            "Bytes allocated by the application, as reported by jemalloc stats.allocated",
            jemalloc_allocated_bytes.clone(),
        );
        registry.register(
            "kura_jemalloc_resident_bytes",
            "Bytes in physically resident pages mapped by jemalloc (stats.resident): allocator metadata, pages backing active allocations, and unused dirty pages",
            jemalloc_resident_bytes.clone(),
        );
        registry.register(
            "kura_jemalloc_retained_bytes",
            "Bytes of virtual memory retained by jemalloc rather than returned to the OS (stats.retained); typically decommitted or purged, so not strongly associated with physical memory",
            jemalloc_retained_bytes.clone(),
        );
        registry.register(
            "kura_rocksdb_block_cache_usage_bytes",
            "RocksDB block cache usage in bytes",
            rocksdb_block_cache_usage_bytes.clone(),
        );
        registry.register(
            "kura_rocksdb_block_cache_pinned_usage_bytes",
            "Pinned RocksDB block cache usage in bytes",
            rocksdb_block_cache_pinned_usage_bytes.clone(),
        );
        registry.register(
            "kura_rocksdb_block_cache_capacity_bytes",
            "Configured RocksDB block cache capacity in bytes",
            rocksdb_block_cache_capacity_bytes.clone(),
        );
        registry.register(
            "kura_rocksdb_write_buffer_usage_bytes",
            "RocksDB write buffer manager usage in bytes",
            rocksdb_write_buffer_usage_bytes.clone(),
        );
        registry.register(
            "kura_rocksdb_write_buffer_capacity_bytes",
            "Configured RocksDB write buffer manager capacity in bytes",
            rocksdb_write_buffer_capacity_bytes.clone(),
        );
        registry.register(
            "kura_memory_pressure_state",
            "Current memory pressure state where 0=normal, 1=constrained, 2=critical",
            memory_pressure_state.clone(),
        );
        registry.register(
            "kura_memory_soft_limit_bytes",
            "Configured soft memory limit in bytes",
            memory_soft_limit_bytes.clone(),
        );
        registry.register(
            "kura_memory_hard_limit_bytes",
            "Configured hard memory limit in bytes",
            memory_hard_limit_bytes.clone(),
        );
        registry.register(
            "kura_memory_protection_min_bytes",
            "Control-group memory.min: memory the kernel will not reclaim from this node. Zero when the orchestrator grants no protection",
            memory_protection_min_bytes.clone(),
        );
        registry.register(
            "kura_memory_protection_low_bytes",
            "Control-group memory.low: memory reclaimed from this node only once unprotected memory is exhausted. Zero when the orchestrator grants no protection",
            memory_protection_low_bytes.clone(),
        );
        registry.register(
            "kura_memory_transient_reserved_bytes",
            "Predicted transient bytes reserved by admitted concurrent work",
            memory_transient_reserved_bytes.clone(),
        );
        registry.register(
            "kura_memory_transient_capacity_bytes",
            "Transient admission capacity: the anonymous-memory budget every upload, response stream and REAPI materialization is admitted against",
            memory_transient_capacity_bytes.clone(),
        );
        registry.register(
            "kura_memory_elastic_transient_capacity_bytes",
            "Ceiling headroom above the floor-derived transient budget, lent to remote-execution write decoding while memory pressure is normal. Zero when no floor is published, because the budget is already the whole headroom",
            memory_elastic_transient_capacity_bytes.clone(),
        );
        registry.register(
            "kura_memory_elastic_transient_reserved_bytes",
            "Borrowed ceiling headroom currently held. Non-zero means writes are outgrowing the pod's floor and are being served from headroom rather than shed; sustained residency is the signal to raise the account's memory profile",
            memory_elastic_transient_reserved_bytes.clone(),
        );
        registry.register(
            "kura_foreground_memory_waiters",
            "Foreground requests currently waiting for memory admission",
            foreground_memory_waiters.clone(),
        );
        registry.register(
            "kura_response_stream_pool_capacity_bytes",
            "Configured process-wide byte capacity shared by HTTP and ByteStream response streams",
            response_stream_pool_capacity_bytes.clone(),
        );
        registry.register(
            "kura_response_stream_foreground_pool_capacity_bytes",
            "Share of the response-stream pool a public HTTP or ByteStream response can hold, after the background reservation",
            response_stream_foreground_pool_capacity_bytes.clone(),
        );
        registry.register(
            "kura_response_stream_degraded_slots",
            "Concurrent degraded response streams allowed, counted at Hyper's per-stream send buffer",
            response_stream_degraded_slots.clone(),
        );
        registry.register(
            "kura_response_stream_reserved_bytes",
            "Response-stream bytes currently reserved by protocol",
            response_stream_reserved_bytes.clone(),
        );
        registry.register(
            "kura_response_stream_active",
            "Active admitted response streams by protocol",
            response_stream_active.clone(),
        );
        registry.register(
            "kura_response_stream_waiters",
            "Response streams waiting for shared byte and memory admission by protocol",
            response_stream_waiters.clone(),
        );
        registry.register(
            "kura_response_stream_admissions_total",
            "Response stream admission outcomes by protocol",
            response_stream_admissions.clone(),
        );
        registry.register(
            "kura_response_stream_wait_duration_seconds",
            "Time spent acquiring response stream admission by protocol",
            response_stream_wait_duration.clone(),
        );
        registry.register(
            "kura_memory_pressure_transitions_total",
            "Memory pressure state transitions",
            memory_pressure_transitions.clone(),
        );
        registry.register(
            "kura_background_work_paused",
            "Whether a background worker is currently paused due to memory pressure",
            background_work_paused.clone(),
        );
        registry.register(
            "kura_memory_actions_total",
            "Memory pressure actions taken by the node",
            memory_actions.clone(),
        );
        registry.register(
            "kura_memory_action_bytes_total",
            "Bytes covered by memory pressure actions taken by the node",
            memory_action_bytes.clone(),
        );
        registry.register(
            "kura_snapshot_cache_bytes",
            "Estimated bytes retained by action-cache snapshot indexes and encoded full views",
            snapshot_cache_bytes.clone(),
        );
        registry.register(
            "kura_snapshot_cache_capacity_bytes",
            "Configured action-cache snapshot retained-byte capacity",
            snapshot_cache_capacity_bytes.clone(),
        );
        registry.register(
            "kura_snapshot_cache_namespaces",
            "Namespaces currently retained in the action-cache snapshot cache",
            snapshot_cache_namespaces.clone(),
        );
        registry.register(
            "kura_snapshot_cache_entries",
            "Action-cache entries currently retained across snapshot indexes",
            snapshot_cache_entries.clone(),
        );
        registry.register(
            "kura_snapshot_cache_nodes",
            "Output nodes currently retained across snapshot indexes",
            snapshot_cache_nodes.clone(),
        );
        registry.register(
            "kura_snapshot_cache_served_full_bytes",
            "Encoded full-snapshot bytes retained for serves during reconciliation",
            snapshot_cache_served_full_bytes.clone(),
        );
        registry.register(
            "kura_traffic_state",
            "Current traffic state for this node: 0=joining, 1=serving, 2=draining",
            traffic_state.clone(),
        );
        registry.register(
            "kura_ready_state",
            "Current readiness state for this node: 1=ready, 0=not ready",
            ready_state.clone(),
        );
        registry.register(
            "kura_drain_state",
            "Current drain state for this node: 1=draining, 0=not draining",
            drain_state.clone(),
        );
        registry.register(
            "kura_membership_generation",
            "Membership view generation; increments on every peer topology change",
            membership_generation.clone(),
        );
        registry.register(
            "kura_membership_peer_changes_total",
            "Peers that entered (change=discovered) or left (change=lost) the membership view",
            membership_peer_changes.clone(),
        );
        registry.register(
            "kura_initial_discovery_completed",
            "Whether the first membership discovery pass has completed",
            initial_discovery_completed.clone(),
        );
        registry.register(
            "kura_writer_lock_owned",
            "Whether this process currently owns the single-writer data-dir lock",
            writer_lock_owned.clone(),
        );
        registry.register(
            "kura_startup_recovery_phase",
            "Startup recovery phase",
            startup_recovery_phase.clone(),
        );
        registry.register(
            "kura_startup_recovery_last_progress_timestamp_seconds",
            "Unix timestamp of the last completed recovery work or phase transition",
            startup_recovery_last_progress_timestamp_seconds.clone(),
        );
        registry.register(
            "kura_startup_recovery_completed_pages",
            "Completed startup recovery scan pages",
            startup_recovery_completed_pages.clone(),
        );
        registry.register(
            "kura_startup_recovery_committed_batches",
            "Committed startup recovery deletion batches",
            startup_recovery_committed_batches.clone(),
        );
        registry.register(
            "kura_writer_lock_acquire_failures_total",
            "Number of writer-lock acquisition failures detected during startup or tests",
            writer_lock_acquire_failures.clone(),
        );
        registry.register(
            "kura_promotion_queue_depth",
            "Artifacts queued for background promotion out of Old segments",
            promotion_queue_depth.clone(),
        );
        registry.register(
            "kura_promotion_failures_total",
            "Background segment promotions that failed (the artifact stays in its Old segment and may be reclaimed with it)",
            promotion_failures.clone(),
        );
        registry.register(
            "kura_peer_connection_failures_total",
            "Peer-plane request failures: outbox replication deliveries and backfill passes that errored against a peer",
            peer_connection_failures.clone(),
        );
        registry.register(
            "kura_peer_dial_refusals_total",
            "Peer dials the managed dial policy refused (mode=enforce) or would refuse (mode=audit), by reason",
            peer_dial_refusals.clone(),
        );
        registry.register(
            "kura_promotion_drops_total",
            "Promotions dropped for lack of queue room, by the trigger that queued them",
            promotion_drops.clone(),
        );
        registry.register(
            "kura_mmap_partial_page_exemptions_total",
            "Times an artifact was served via mmap only because the file's final partial page was exempted from the residency gate while its mincore bit was clear (the path that may fault one cold page on a worker)",
            mmap_partial_page_exemptions.clone(),
        );
        registry.register(
            "kura_process_start_time_seconds",
            "Unix timestamp when the current Kura process started",
            process_start_time_seconds.clone(),
        );

        let inflight = Arc::new(InflightMetrics {
            http: http_inflight_requests,
            public_http: public_http_inflight_requests,
            grpc: grpc_inflight_requests,
        });
        let metrics = Self {
            inner: Arc::new(MetricsInner {
                region: region.clone(),
                tenant_id: tenant_id.clone(),
                registry: Arc::new(Mutex::new(registry)),
                rollout_snapshot,
                http_requests,
                http_request_duration,
                internal_backfill_request_duration,
                backfill_bodies_peer_requests,
                backfill_bodies_peer_label_set: Arc::new(Mutex::new(HashSet::new())),
                public_request_latency,
                public_latency_by_transport,
                public_http_latency,
                public_grpc_latency,
                http_exceptions,
                artifact_reads,
                artifact_writes,
                segment_fsyncs,
                action_cache_cascade_removed,
                action_cache_unservable_replica_declined,
                reapi_chunking_events,
                reapi_chunking_bytes,
                reapi_inline_fallbacks,
                artifact_read_bytes,
                artifact_write_bytes,
                artifact_write_size_bytes,
                artifact_egress_completions,
                artifact_egress_bytes,
                artifact_egress_duration,
                artifact_egress_throughput,
                artifact_serving_paths,
                segment_refreshes,
                segment_refresh_bytes,
                segment_refresh_duration,
                segment_evicted_artifacts,
                segment_shed_age_seconds,
                disk_pressure_reclaimed_bytes,
                capacity_eviction_reports_dropped,
                replication_requests,
                replication_request_duration,
                replication_apply_results,
                replication_bandwidth_configured_limit_bytes_per_second,
                replication_bandwidth_effective_limit_bytes_per_second,
                replication_bandwidth_public_latency_target_ms,
                multipart_parts,
                capacity_sheds,
                build_info,
                node_info,
                node_geo,
                file_descriptor_wait,
                file_operations,
                file_operation_duration,
                file_operation_bytes,
                file_descriptor_in_use,
                file_descriptor_available,
                file_descriptor_waiting,
                file_descriptor_capacity,
                inflight,
                hot_read,
                hot_write,
                reapi_latency: ReapiLatencyMetrics::default(),
                http_hot: HttpHotMetrics::default(),
                artifact_hot: ArtifactHotMetrics::default(),
                grpc_write_admission,
                public_request_latency_ewma_ms,
                segment_handles_cached,
                segment_handle_cache_capacity,
                segment_handle_cache_lookups,
                segment_handle_evictions,
                manifest_index_entries,
                manifest_cache_bytes,
                manifest_cache_capacity_bytes,
                manifest_cache_lookups,
                manifest_cache_admissions,
                manifest_cache_evictions,
                manifest_index_rebuilds,
                manifest_index_rebuild_duration,
                sync_forward_index_entries,
                sync_forward_index_dropped,
                sync_forward_cursor_lag_entries,
                sync_forward_cursor_lag_seconds,
                sync_forward_fell_behind,
                sync_forward_drain_timeout,
                relaxed_durability_sync_failures,
                sync_pull_links,
                region_sync_last_success_age_seconds,
                region_watermark_age_seconds,
                region_sync_lag_seconds,
                region_listing_bound_lag_seconds,
                region_sync_entries_listed,
                region_sync_bytes_fetched,
                migration_bridge_armed,
                migration_bridge_ready,
                migration_bridge_last_proof_age_seconds,
                migration_reproof_failures,
                region_sync_last_cycle_duration_seconds,
                peer_clock_skew_seconds,
                gateway_role,
                gateway_role_changes,
                multipart_uploads,
                multipart_upload_capacity,
                multipart_upload_waiters,
                multipart_upload_admissions,
                multipart_upload_admission_duration,
                tmp_dir_bytes,
                data_dir_bytes,
                discovered_peer_nodes,
                backfill_horizon_age_ms,
                backfill_listing_pages,
                backfill_listed_tuples,
                backfill_bodies,
                backfill_applied_bytes,
                backfill_retry_backoffs,
                backfill_pass_listed_tuples,
                backfill_pass_resolved_tuples,
                backfill_pass_events,
                backfill_ring_fullness_percent,
                analytics_events,
                analytics_batches,
                analytics_batch_duration,
                analytics_queue_depth,
                analytics_queue_capacity,
                analytics_outbox_depth_entries,
                analytics_circuit_state,
                analytics_circuit_transitions,
                segment_generation_counts,
                auth_decisions,
                auth_decision_duration,
                auth_cache,
                auth_hot,
                auth_backend_requests,
                auth_backend_duration,
                process_resident_memory_bytes,
                process_resident_anon_bytes,
                process_resident_file_bytes,
                process_virtual_memory_bytes,
                container_memory_current_bytes,
                container_memory_pressure_bytes,
                container_memory_working_set_bytes,
                container_memory_limit_bytes,
                container_memory_anon_bytes,
                container_memory_file_bytes,
                container_memory_kernel_bytes,
                container_memory_slab_reclaimable_bytes,
                container_memory_slab_unreclaimable_bytes,
                container_memory_inactive_file_bytes,
                container_memory_reclaimable_inactive_file_bytes,
                container_memory_shmem_bytes,
                container_memory_file_dirty_bytes,
                container_memory_file_writeback_bytes,
                container_memory_max_events,
                container_memory_oom_events,
                container_memory_oom_kill_events,
                container_memory_workingset_refault_file,
                jemalloc_allocated_bytes,
                jemalloc_resident_bytes,
                jemalloc_retained_bytes,
                rocksdb_block_cache_usage_bytes,
                rocksdb_block_cache_pinned_usage_bytes,
                rocksdb_block_cache_capacity_bytes,
                rocksdb_write_buffer_usage_bytes,
                rocksdb_write_buffer_capacity_bytes,
                memory_pressure_state,
                memory_soft_limit_bytes,
                memory_hard_limit_bytes,
                memory_protection_min_bytes,
                memory_protection_low_bytes,
                memory_transient_reserved_bytes,
                memory_transient_capacity_bytes,
                memory_elastic_transient_capacity_bytes,
                memory_elastic_transient_reserved_bytes,
                foreground_memory_waiters,
                response_stream_pool_capacity_bytes,
                response_stream_foreground_pool_capacity_bytes,
                response_stream_degraded_slots,
                response_stream,
                response_stream_waiters,
                response_stream_admissions,
                response_stream_wait_duration,
                memory_pressure_transitions,
                background_work_paused,
                memory_actions,
                memory_action_bytes,
                snapshot_cache_bytes,
                snapshot_cache_capacity_bytes,
                snapshot_cache_namespaces,
                snapshot_cache_entries,
                snapshot_cache_nodes,
                snapshot_cache_served_full_bytes,
                traffic_state,
                ready_state,
                drain_state,
                membership_generation,
                membership_peer_changes,
                initial_discovery_completed,
                writer_lock_owned,
                writer_lock_acquire_failures,
                startup_recovery_phase,
                startup_recovery_last_progress_timestamp_seconds,
                startup_recovery_completed_pages,
                startup_recovery_committed_batches,

                mmap_partial_page_exemptions,
                promotion_queue_depth,
                promotion_failures,
                peer_connection_failures,
                peer_dial_refusals,
                promotion_drops,
            }),
        };

        metrics
            .build_info
            .get_or_create(&BuildInfoLabels {
                version: VERSION.to_owned(),
            })
            .set(1);
        metrics
            .node_info
            .get_or_create(&NodeInfoLabels { region, tenant_id })
            .set(1);

        metrics
    }

    pub fn region(&self) -> &str {
        &self.region
    }

    pub fn record_node_geo(&self, location: &NodeLocation) {
        self.node_geo
            .get_or_create(&NodeGeoLabels {
                region: self.region.clone(),
                tenant_id: self.tenant_id.clone(),
                country: location
                    .country
                    .clone()
                    .unwrap_or_else(|| "unknown".to_owned()),
                subdivision: location.subdivision.clone().unwrap_or_default(),
            })
            .set(1);
    }

    pub fn record_http(
        &self,
        route: impl Into<Cow<'static, str>>,
        status: StatusCode,
        duration: Duration,
    ) {
        let route = route.into();
        let status_code = status.as_u16();
        let record_public_duration = records_public_http_metrics(&route);
        let internal_backfill_route = route
            .starts_with(INTERNAL_BACKFILL_ROUTE_PREFIX)
            .then(|| route.clone());
        let exception_route = status.is_server_error().then(|| route.clone());
        if let Some(counter) =
            self.http_hot
                .request_counter(&self.http_requests, &route, status_code)
        {
            counter.inc();
        } else {
            self.http_requests
                .get_or_create(&HttpRequestLabels {
                    route,
                    status: status_code,
                })
                .inc();
        }
        if record_public_duration {
            self.http_request_duration.observe(duration.as_secs_f64());
        }
        // Internal routes are excluded from the public duration histogram, so
        // backfill endpoints get their own route-labeled timing family.
        if let Some(route) = internal_backfill_route {
            self.internal_backfill_request_duration
                .get_or_create(&InternalBackfillRouteLabels { route })
                .observe(duration.as_secs_f64());
        }

        if let Some(route) = exception_route {
            self.http_exceptions
                .get_or_create(&HttpExceptionLabels {
                    route,
                    kind: "server_error".into(),
                })
                .inc();
        }
    }

    pub fn record_backfill_bodies_peer_request(&self, peer: &str, outcome: &str) {
        // prometheus_client families never evict a label set, so unbounded
        // client-certificate identities (routine rotation or a hostile
        // certificate mill) would grow the series set forever. Mesh peers are
        // few: the first BACKFILL_BODIES_PEER_LABEL_CAPACITY distinct
        // identities keep per-peer series; churn beyond that is rotation
        // noise or abuse and folds into a fixed "other" label.
        let peer = {
            let mut seen = self
                .backfill_bodies_peer_label_set
                .lock()
                .expect("backfill bodies peer label set lock poisoned");
            if seen.contains(peer) {
                peer
            } else if seen.len() < BACKFILL_BODIES_PEER_LABEL_CAPACITY {
                seen.insert(peer.to_owned());
                peer
            } else {
                BACKFILL_BODIES_PEER_LABEL_OTHER
            }
        };
        self.backfill_bodies_peer_requests
            .get_or_create(&BackfillBodiesPeerLabels {
                peer: peer.to_owned(),
                outcome: outcome.to_owned(),
            })
            .inc();
    }

    pub fn record_artifact_read(&self, producer: ArtifactProducer, result: &str, bytes: u64) {
        if producer == ArtifactProducer::Reapi && result == "ok" {
            self.hot_read.reapi_ok_reads.inc();
            if bytes > 0 {
                self.hot_read.reapi_ok_read_bytes.inc_by(bytes);
            }
            return;
        }
        if result == "ok" {
            let slots = self.artifact_hot.slots(producer);
            slots
                .read_ok
                .get_or_init(|| {
                    self.artifact_reads.get_or_create_owned(&ArtifactOpLabels {
                        producer: producer.as_str().to_owned(),
                        result: "ok".to_owned(),
                    })
                })
                .inc();
            if bytes > 0 {
                slots
                    .read_ok_bytes
                    .get_or_init(|| {
                        self.artifact_read_bytes
                            .get_or_create_owned(&ArtifactOpLabels {
                                producer: producer.as_str().to_owned(),
                                result: "ok".to_owned(),
                            })
                    })
                    .inc_by(bytes);
            }
            return;
        }
        if result == "not_found" && bytes == 0 {
            let slots = self.artifact_hot.slots(producer);
            slots
                .read_not_found
                .get_or_init(|| {
                    self.artifact_reads.get_or_create_owned(&ArtifactOpLabels {
                        producer: producer.as_str().to_owned(),
                        result: "not_found".to_owned(),
                    })
                })
                .inc();
            return;
        }
        let labels = ArtifactOpLabels {
            producer: producer.as_str().to_owned(),
            result: result.to_owned(),
        };
        self.artifact_reads.get_or_create(&labels).inc();
        if bytes > 0 {
            self.artifact_read_bytes
                .get_or_create(&labels)
                .inc_by(bytes);
        }
    }

    pub fn record_artifact_serving_path(&self, path: &str) {
        if path == "streaming" {
            self.hot_read.streaming_serves.inc();
            return;
        }
        if let Some(counter) = self
            .artifact_hot
            .serving_path(&self.artifact_serving_paths, path)
        {
            counter.inc();
            return;
        }
        self.artifact_serving_paths
            .get_or_create(&ArtifactServingPathLabels {
                path: path.to_owned(),
            })
            .inc();
    }

    pub fn record_artifact_write(&self, producer: ArtifactProducer, result: &str, bytes: u64) {
        if producer == ArtifactProducer::Reapi {
            match result {
                "ok" => {
                    self.hot_write.reapi_ok_writes.inc();
                    if bytes > 0 {
                        self.hot_write.reapi_ok_write_bytes.inc_by(bytes);
                        self.hot_write.reapi_write_size_bytes.observe(bytes as f64);
                    }
                    return;
                }
                // A damped action-cache refresh shares the hot path of the
                // write it declines to perform, so it gets the same pre-created
                // counter rather than the label-allocating Family lookup. It
                // stores nothing, so it carries no bytes and observes no size.
                "damped" => {
                    self.hot_write.reapi_damped_writes.inc();
                    return;
                }
                _ => {}
            }
        }
        let labels = ArtifactOpLabels {
            producer: producer.as_str().to_owned(),
            result: result.to_owned(),
        };
        self.artifact_writes.get_or_create(&labels).inc();
        if bytes > 0 {
            self.artifact_write_bytes
                .get_or_create(&labels)
                .inc_by(bytes);
            self.artifact_write_size_bytes
                .get_or_create(&ArtifactRouteLabels {
                    producer: producer.as_str().to_owned(),
                })
                .observe(bytes as f64);
        }
    }

    pub fn record_artifact_egress(
        &self,
        producer: ArtifactProducer,
        result: &str,
        bytes: u64,
        duration: Duration,
    ) {
        let slots = self.artifact_hot.slots(producer);
        if result == "ok" {
            slots
                .egress_ok_completions
                .get_or_init(|| {
                    self.artifact_egress_completions
                        .get_or_create_owned(&ArtifactOpLabels {
                            producer: producer.as_str().to_owned(),
                            result: "ok".to_owned(),
                        })
                })
                .inc();
            if bytes > 0 {
                slots
                    .egress_ok_bytes
                    .get_or_init(|| {
                        self.artifact_egress_bytes
                            .get_or_create_owned(&ArtifactOpLabels {
                                producer: producer.as_str().to_owned(),
                                result: "ok".to_owned(),
                            })
                    })
                    .inc_by(bytes);
            }
        } else {
            let labels = ArtifactOpLabels {
                producer: producer.as_str().to_owned(),
                result: result.to_owned(),
            };
            self.artifact_egress_completions
                .get_or_create(&labels)
                .inc();
            if bytes > 0 {
                self.artifact_egress_bytes
                    .get_or_create(&labels)
                    .inc_by(bytes);
            }
        }
        let seconds = duration.as_secs_f64();
        slots
            .egress_duration
            .get_or_init(|| {
                self.artifact_egress_duration
                    .get_or_create_owned(&ArtifactRouteLabels {
                        producer: producer.as_str().to_owned(),
                    })
            })
            .observe(seconds);
        if bytes > 0 && seconds > 0.0 {
            slots
                .egress_throughput
                .get_or_init(|| {
                    self.artifact_egress_throughput
                        .get_or_create_owned(&ArtifactRouteLabels {
                            producer: producer.as_str().to_owned(),
                        })
                })
                .observe(bytes as f64 / seconds);
        }
    }

    pub fn observe_public_request_latency(&self, transport: &str, route: &str, duration: Duration) {
        let seconds = duration.as_secs_f64();
        match transport {
            "http" => self.public_http_latency.observe(seconds),
            "grpc" => self.public_grpc_latency.observe(seconds),
            _ => self
                .public_latency_by_transport
                .get_or_create(&PublicTransportLatencyLabels {
                    transport: transport.to_owned(),
                })
                .observe(seconds),
        }
        if transport == "grpc" {
            let histogram = match route {
                "/google.bytestream.ByteStream/Read" => {
                    Some(&self.hot_read.bytestream_public_latency)
                }
                "/google.bytestream.ByteStream/Write" => {
                    Some(&self.hot_write.bytestream_public_latency)
                }
                _ => None,
            };
            if let Some(histogram) = histogram {
                histogram.observe(seconds);
                return;
            }
            if let Some(histogram) = self
                .reapi_latency
                .histogram(&self.public_request_latency, route)
            {
                histogram.observe(seconds);
                return;
            }
        } else if transport == "http"
            && let Some(histogram) = self
                .http_hot
                .latency_histogram(&self.public_request_latency, route)
        {
            histogram.observe(seconds);
            return;
        }
        self.public_request_latency
            .get_or_create(&PublicRequestLatencyLabels {
                transport: transport.to_owned(),
                route: route.to_owned(),
            })
            .observe(seconds);
    }

    pub fn record_segment_refresh(
        &self,
        producer: ArtifactProducer,
        result: &str,
        trigger: &str,
        bytes: u64,
        duration: Duration,
    ) {
        let labels = SegmentRefreshLabels {
            producer: producer.as_str().to_owned(),
            result: result.to_owned(),
            trigger: trigger.to_owned(),
        };
        self.segment_refreshes.get_or_create(&labels).inc();
        if bytes > 0 {
            self.segment_refresh_bytes
                .get_or_create(&labels)
                .inc_by(bytes);
        }
        self.segment_refresh_duration
            .get_or_create(&SegmentRefreshRouteLabels {
                producer: producer.as_str().to_owned(),
                trigger: trigger.to_owned(),
            })
            .observe(duration.as_secs_f64());
    }

    /// A promotion the queue had no room for. Split by trigger because the two
    /// classes mean different things: a dropped `serve` entry costs a later
    /// read some latency, while a dropped vouched entry means the node made a
    /// promise to a client it then did nothing to keep.
    pub fn record_promotion_drop(&self, trigger: &str) {
        self.promotion_drops
            .get_or_create(&RefreshTriggerLabels {
                trigger: trigger.to_owned(),
            })
            .inc();
    }

    /// A refresh the pressure gate declined. Counted on the same family as
    /// completed refreshes so one query covers both, and deliberately kept off
    /// the duration and bytes families, which describe work actually done.
    pub fn record_segment_refresh_skipped(&self, producer: ArtifactProducer, trigger: &str) {
        self.segment_refreshes
            .get_or_create(&SegmentRefreshLabels {
                producer: producer.as_str().to_owned(),
                result: "pressure_skipped".to_owned(),
                trigger: trigger.to_owned(),
            })
            .inc();
    }

    pub fn record_segment_eviction(
        &self,
        producer: ArtifactProducer,
        result: &str,
        artifacts: u64,
    ) {
        if artifacts == 0 {
            return;
        }
        self.segment_evicted_artifacts
            .get_or_create(&ArtifactOpLabels {
                producer: producer.as_str().to_owned(),
                result: result.to_owned(),
            })
            .inc_by(artifacts);
    }

    pub fn record_disk_pressure_reclamation(&self, bytes: u64) {
        self.disk_pressure_reclaimed_bytes.inc_by(bytes);
    }

    pub fn record_segment_shed_age(&self, seconds: f64) {
        self.segment_shed_age_seconds.observe(seconds);
    }

    pub fn record_capacity_eviction_report_dropped(&self) {
        self.capacity_eviction_reports_dropped.inc();
    }

    pub fn record_action_cache_cascade(&self, removed_entries: u64) {
        if removed_entries == 0 {
            return;
        }
        self.action_cache_cascade_removed.inc_by(removed_entries);
    }

    pub fn record_action_cache_unservable_replica_declined(&self) {
        self.action_cache_unservable_replica_declined.inc();
    }

    pub fn record_reapi_chunking_event(&self, operation: &str, outcome: &str) {
        self.reapi_chunking_events
            .get_or_create(&ReapiChunkingEventLabels {
                operation: operation.to_owned(),
                outcome: outcome.to_owned(),
            })
            .inc();
    }

    pub fn record_reapi_inline_fallback(&self) {
        self.reapi_inline_fallbacks.inc();
    }

    pub fn record_reapi_chunking_bytes(&self, kind: &str, bytes: u64) {
        self.reapi_chunking_bytes
            .get_or_create(&ReapiChunkingBytesLabels {
                kind: kind.to_owned(),
            })
            .inc_by(bytes);
    }

    pub fn record_replication(
        &self,
        target: &str,
        operation: &str,
        result: &str,
        duration: Duration,
    ) {
        let target = replication_target_label(target);
        self.replication_requests
            .get_or_create(&ReplicationLabels {
                target,
                operation: operation.to_owned(),
                result: result.to_owned(),
            })
            .inc();
        self.replication_request_duration
            .get_or_create(&ReplicationRouteLabels {
                operation: operation.to_owned(),
            })
            .observe(duration.as_secs_f64());
        if result == "error" {
            self.note_peer_connection_failure();
        }
    }

    pub fn record_peer_dial_refusal(&self, mode: &'static str, reason: &'static str) {
        self.peer_dial_refusals
            .get_or_create(&PeerDialRefusalLabels {
                mode: mode.to_owned(),
                reason: reason.to_owned(),
            })
            .inc();
    }

    pub fn note_peer_connection_failure(&self) {
        self.peer_connection_failures.inc();
        self.rollout_snapshot
            .peer_connection_failure_count
            .fetch_add(1, Ordering::Relaxed);
    }

    pub fn record_replication_apply(&self, source: &str, item_type: &str, outcome: &str) {
        self.replication_apply_results
            .get_or_create(&ReplicationApplyLabels {
                source: source.to_owned(),
                item_type: item_type.to_owned(),
                outcome: outcome.to_owned(),
            })
            .inc();
    }

    pub fn update_replication_bandwidth_limits(
        &self,
        configured_bytes_per_second: u64,
        effective_bytes_per_second: u64,
        public_latency_target_ms: u64,
    ) {
        self.replication_bandwidth_configured_limit_bytes_per_second
            .set(configured_bytes_per_second as i64);
        self.replication_bandwidth_effective_limit_bytes_per_second
            .set(effective_bytes_per_second as i64);
        self.replication_bandwidth_public_latency_target_ms
            .set(public_latency_target_ms as i64);
    }

    /// One shed request, labelled by which limit refused it.
    ///
    /// The HTTP status cannot carry this: 429 is shared by every shed, and
    /// `kura_http_requests_total` has no method label, so the read routes that
    /// also accept writes cannot be split by route either. Alert rules that
    /// mean "response-stream pressure" specifically have to select on `kind`
    /// rather than on a bare 429.
    pub fn record_capacity_shed(&self, kind: &str) {
        self.capacity_sheds
            .get_or_create(&CapacityShedLabels {
                kind: kind.to_owned(),
            })
            .inc();
    }

    pub fn record_multipart_part(&self, result: &str) {
        self.multipart_parts
            .get_or_create(&MultipartLabels {
                result: result.to_owned(),
            })
            .inc();
    }

    pub fn record_file_descriptor_wait(&self, result: &str, duration: Duration) {
        self.file_descriptor_wait
            .get_or_create(&FileDescriptorWaitLabels {
                result: result.to_owned(),
            })
            .observe(duration.as_secs_f64());
        if result == "timeout" {
            self.rollout_snapshot
                .fd_timeout_count
                .fetch_add(1, Ordering::Relaxed);
        }
    }

    pub fn record_file_operation(
        &self,
        operation: &str,
        result: &str,
        duration: Duration,
        bytes: u64,
    ) {
        let labels = FileOperationLabels {
            operation: operation.to_owned(),
            result: result.to_owned(),
        };
        self.file_operations.get_or_create(&labels).inc();
        self.file_operation_duration
            .get_or_create(&FileOperationRouteLabels {
                operation: operation.to_owned(),
            })
            .observe(duration.as_secs_f64());
        if bytes > 0 {
            self.file_operation_bytes
                .get_or_create(&labels)
                .inc_by(bytes);
        }
    }

    pub fn update_file_descriptor_pool(
        &self,
        capacity: usize,
        in_use: usize,
        available: usize,
        waiting: usize,
    ) {
        self.file_descriptor_capacity.set(capacity as i64);
        self.file_descriptor_in_use.set(in_use as i64);
        self.file_descriptor_available.set(available as i64);
        self.file_descriptor_waiting.set(waiting as i64);
    }

    pub fn update_http_inflight(&self, count: usize) {
        self.inflight.update_http(count);
    }

    pub fn update_public_http_inflight(&self, count: usize) {
        self.inflight.update_public_http(count);
    }

    pub fn update_public_request_latency_ewma(&self, duration: Duration) {
        self.public_request_latency_ewma_ms
            .set(duration.as_millis().min(i64::MAX as u128) as i64);
    }

    pub fn update_grpc_inflight(&self, count: usize) {
        self.inflight.update_grpc(count);
    }

    pub fn inflight_metrics(&self) -> Arc<InflightMetrics> {
        self.inflight.clone()
    }

    pub fn grpc_write_admission_metrics(&self) -> Arc<GrpcWriteAdmissionMetrics> {
        self.grpc_write_admission.clone()
    }

    pub fn analytics_queue_metrics(&self) -> Arc<AnalyticsQueueMetrics> {
        let counter = |result: &str| {
            self.analytics_events.get_or_create_owned(&AnalyticsLabels {
                pipeline: "queue".to_owned(),
                result: result.to_owned(),
            })
        };
        Arc::new(AnalyticsQueueMetrics {
            enqueued: counter("enqueued"),
            dropped: counter("dropped"),
            depth: self.analytics_queue_depth.clone(),
            capacity: self.analytics_queue_capacity.clone(),
        })
    }

    pub fn update_segment_handles_cached(&self, cached: usize) {
        self.segment_handles_cached.set(cached as i64);
    }

    pub fn update_segment_handle_cache_capacity(&self, capacity: usize) {
        self.segment_handle_cache_capacity.set(capacity as i64);
    }

    pub fn record_segment_handle_cache_lookup(&self, result: &str) {
        if result == "hit" {
            self.hot_read.segment_handle_hits.inc();
            return;
        }
        self.segment_handle_cache_lookups
            .get_or_create(&SegmentHandleCacheLookupLabels {
                result: result.to_owned(),
            })
            .inc();
    }

    pub fn record_segment_handle_evictions(&self, reason: &str, count: u64) {
        if count == 0 {
            return;
        }
        self.segment_handle_evictions
            .get_or_create(&SegmentHandleEvictionLabels {
                reason: reason.to_owned(),
            })
            .inc_by(count);
    }

    pub fn update_manifest_index_entries(&self, entries: usize) {
        self.manifest_index_entries.set(entries as i64);
    }

    pub fn update_manifest_cache_bytes(&self, bytes: usize) {
        self.manifest_cache_bytes.set(bytes as i64);
    }

    pub fn update_manifest_cache_capacity_bytes(&self, bytes: usize) {
        self.manifest_cache_capacity_bytes.set(bytes as i64);
    }

    pub fn record_manifest_cache_lookup(&self, result: &str) {
        self.record_manifest_cache_lookups(result, 1);
    }

    pub fn record_manifest_cache_lookups(&self, result: &str, count: u64) {
        if count == 0 {
            return;
        }
        if result == "hit" {
            self.hot_read.manifest_hits.inc_by(count);
            return;
        }
        self.manifest_cache_lookups
            .get_or_create(&ManifestCacheLookupLabels {
                result: result.to_owned(),
            })
            .inc_by(count);
    }

    pub fn record_manifest_cache_admission(&self, result: &str) {
        self.manifest_cache_admissions
            .get_or_create(&ManifestCacheAdmissionLabels {
                result: result.to_owned(),
            })
            .inc();
    }

    pub fn record_manifest_cache_evictions(&self, reason: &str, count: u64) {
        if count == 0 {
            return;
        }
        self.manifest_cache_evictions
            .get_or_create(&ManifestCacheEvictionLabels {
                reason: reason.to_owned(),
            })
            .inc_by(count);
    }

    pub fn record_manifest_index_rebuild(&self, result: &str, duration: Duration) {
        self.manifest_index_rebuilds
            .get_or_create(&ManifestIndexResultLabels {
                result: result.to_owned(),
            })
            .inc();
        self.manifest_index_rebuild_duration
            .observe(duration.as_secs_f64());
    }

    // ---- Pull-based replication (design §6.2) ----

    pub fn update_sync_feed_depth(&self, rows: u64) {
        self.sync_forward_index_entries.set(rows as i64);
    }

    pub fn record_sync_feed_dropped(&self, rows: u64) {
        self.sync_forward_index_dropped.inc_by(rows);
    }

    pub fn set_sync_forward_cursor_lag(&self, peer: &str, entries: u64, seconds: u64) {
        let labels = SyncPeerLabels {
            peer: peer.to_owned(),
        };
        self.sync_forward_cursor_lag_entries
            .get_or_create(&labels)
            .set(entries as i64);
        self.sync_forward_cursor_lag_seconds
            .get_or_create(&labels)
            .set(seconds as i64);
    }

    pub fn clear_sync_forward_cursor_lag(&self, peer: &str) {
        let labels = SyncPeerLabels {
            peer: peer.to_owned(),
        };
        self.sync_forward_cursor_lag_entries.remove(&labels);
        self.sync_forward_cursor_lag_seconds.remove(&labels);
    }

    pub fn record_sync_forward_fell_behind(&self, reason: &str) {
        self.sync_forward_fell_behind
            .get_or_create(&SyncReasonLabels {
                reason: reason.to_owned(),
            })
            .inc();
    }

    pub fn record_sync_forward_drain_timeout(&self) {
        self.sync_forward_drain_timeout.inc();
    }

    pub fn record_relaxed_durability_sync_failure(&self) {
        self.relaxed_durability_sync_failures.inc();
    }

    pub fn update_sync_pull_links(&self, link: &str, count: usize) {
        self.sync_pull_links
            .get_or_create(&SyncLinkLabels {
                link: link.to_owned(),
            })
            .set(count as i64);
    }

    pub fn set_region_sync_last_success_age(&self, region: &str, seconds: u64) {
        self.region_sync_last_success_age_seconds
            .get_or_create(&SyncRegionLabels {
                region: region.to_owned(),
            })
            .set(seconds as i64);
    }

    pub fn set_region_watermark_age(&self, region: &str, seconds: u64) {
        self.region_watermark_age_seconds
            .get_or_create(&SyncRegionLabels {
                region: region.to_owned(),
            })
            .set(seconds as i64);
    }

    pub fn set_region_sync_lag(&self, region: &str, seconds: u64) {
        self.region_sync_lag_seconds
            .get_or_create(&SyncRegionLabels {
                region: region.to_owned(),
            })
            .set(seconds as i64);
    }

    pub fn set_region_listing_bound_lag(&self, seconds: u64) {
        self.region_listing_bound_lag_seconds.set(seconds as i64);
    }

    pub fn clear_region_sync_gauges(&self, region: &str) {
        let labels = SyncRegionLabels {
            region: region.to_owned(),
        };
        self.region_sync_last_success_age_seconds.remove(&labels);
        self.region_watermark_age_seconds.remove(&labels);
        self.region_sync_lag_seconds.remove(&labels);
        self.region_sync_last_cycle_duration_seconds.remove(&labels);
    }

    pub fn record_region_sync_listed(&self, region: &str, entries: u64) {
        self.region_sync_entries_listed
            .get_or_create(&SyncRegionLabels {
                region: region.to_owned(),
            })
            .inc_by(entries);
    }

    pub fn record_region_sync_bytes(&self, region: &str, bytes: u64) {
        self.region_sync_bytes_fetched
            .get_or_create(&SyncRegionLabels {
                region: region.to_owned(),
            })
            .inc_by(bytes);
    }

    // ---- Storage-migration bridge ----

    pub fn update_migration_bridge(&self, armed: bool, ready: bool, last_proof_age: Duration) {
        self.migration_bridge_armed.set(i64::from(armed));
        self.migration_bridge_ready.set(i64::from(ready));
        self.migration_bridge_last_proof_age_seconds
            .set(i64::try_from(last_proof_age.as_secs()).unwrap_or(i64::MAX));
    }

    pub fn record_migration_reproof_failure(&self) {
        self.migration_reproof_failures.inc();
    }

    pub fn set_region_sync_last_cycle_duration(&self, region: &str, duration: Duration) {
        self.region_sync_last_cycle_duration_seconds
            .get_or_create(&SyncRegionLabels {
                region: region.to_owned(),
            })
            .set(duration.as_secs() as i64);
    }

    pub fn set_peer_clock_skew(&self, peer: &str, skew_seconds: i64) {
        self.peer_clock_skew_seconds
            .get_or_create(&SyncPeerLabels {
                peer: peer.to_owned(),
            })
            .set(skew_seconds);
    }

    /// One series per node: `state="gateway"` is 1 while this node holds the
    /// role and `state="standby"` while it does not.
    pub fn update_gateway_role(&self, gateway: bool) {
        self.gateway_role
            .get_or_create(&GatewayRoleLabels {
                state: "gateway".to_owned(),
            })
            .set(i64::from(gateway));
        self.gateway_role
            .get_or_create(&GatewayRoleLabels {
                state: "standby".to_owned(),
            })
            .set(i64::from(!gateway));
    }

    pub fn record_gateway_role_change(&self) {
        self.gateway_role_changes.inc();
    }

    pub fn update_segment_fsyncs(&self, total: u64) {
        // The store tracks the cumulative fsync count as a process-local atomic
        // that resets to 0 on restart, exactly like this Counter. Advance the
        // Counter by the delta since the last sample so `rate()` is well-defined.
        let recorded = self.segment_fsyncs.get();
        if total > recorded {
            self.segment_fsyncs.inc_by(total - recorded);
        }
    }

    pub fn add_multipart_upload_waiter(&self) {
        self.multipart_upload_waiters.inc();
    }

    pub fn remove_multipart_upload_waiter(&self) {
        self.multipart_upload_waiters.dec();
    }

    pub fn record_multipart_upload_admission(&self, outcome: &str, duration: Duration) {
        self.multipart_upload_admissions
            .get_or_create(&MultipartAdmissionLabels {
                outcome: outcome.to_owned(),
            })
            .inc();
        self.multipart_upload_admission_duration
            .observe(duration.as_secs_f64());
    }

    pub fn update_multipart_uploads(&self, count: usize, capacity: usize) {
        self.multipart_uploads.set(count as i64);
        self.multipart_upload_capacity.set(capacity as i64);
    }

    pub fn update_tmp_dir_bytes(&self, bytes: u64) {
        self.tmp_dir_bytes.set(bytes as i64);
    }

    pub fn update_data_dir_bytes(&self, component: &str, bytes: u64) {
        self.data_dir_bytes
            .get_or_create(&DataDirComponentLabels {
                component: component.to_owned(),
            })
            .set(bytes as i64);
    }

    pub fn update_discovered_peer_nodes(&self, count: usize) {
        self.discovered_peer_nodes.set(count as i64);
    }

    pub fn set_backfill_horizon_age_ms(&self, age_ms: u64) {
        self.backfill_horizon_age_ms
            .set(i64::try_from(age_ms).unwrap_or(i64::MAX));
    }

    pub fn record_backfill_listing_page(&self) {
        self.backfill_listing_pages.inc();
    }

    pub fn record_backfill_listed_tuple(&self, decision: &str) {
        self.backfill_listed_tuples
            .get_or_create(&BackfillDecisionLabels {
                decision: decision.to_owned(),
            })
            .inc();
    }

    pub fn record_backfill_body(&self, outcome: &str) {
        self.backfill_bodies
            .get_or_create(&BackfillBodyOutcomeLabels {
                outcome: outcome.to_owned(),
            })
            .inc();
    }

    pub fn record_backfill_applied_bytes(&self, bytes: u64) {
        self.backfill_applied_bytes.inc_by(bytes);
    }

    pub fn record_backfill_retry_backoff(&self, class: &str) {
        self.backfill_retry_backoffs
            .get_or_create(&BackfillRetryLabels {
                class: class.to_owned(),
            })
            .inc();
    }

    pub fn set_backfill_pass_listed_tuples(&self, peer: &str, listed: u64) {
        self.backfill_pass_listed_tuples
            .get_or_create(&BackfillPassPeerLabels {
                peer: peer.to_owned(),
            })
            .set(i64::try_from(listed).unwrap_or(i64::MAX));
    }

    pub fn set_backfill_pass_resolved_tuples(&self, peer: &str, resolved: u64) {
        self.backfill_pass_resolved_tuples
            .get_or_create(&BackfillPassPeerLabels {
                peer: peer.to_owned(),
            })
            .set(i64::try_from(resolved).unwrap_or(i64::MAX));
    }

    // Zero the pass-progress gauges for a peer when its backfill pass ends: a
    // finished or abandoned pass must not freeze at its last mid-pass value,
    // which would read as a live wedge.
    pub fn clear_backfill_pass_progress(&self, peer: &str) {
        self.set_backfill_pass_listed_tuples(peer, 0);
        self.set_backfill_pass_resolved_tuples(peer, 0);
    }

    pub fn record_backfill_pass_event(&self, event: &str) {
        self.backfill_pass_events
            .get_or_create(&BackfillPassEventLabels {
                event: event.to_owned(),
            })
            .inc();
        // A pass that failed is a request that errored against a peer, the
        // successor to the bootstrap-run error the rollout gate used to read.
        if event == "failed" {
            self.note_peer_connection_failure();
        }
    }

    pub fn set_backfill_ring_fullness_percent(&self, percent: u64) {
        self.backfill_ring_fullness_percent
            .set(i64::try_from(percent).unwrap_or(i64::MAX));
    }

    pub fn record_analytics_event(&self, pipeline: &str, result: &str, count: u64) {
        if count == 0 {
            return;
        }
        self.analytics_events
            .get_or_create(&AnalyticsLabels {
                pipeline: pipeline.to_owned(),
                result: result.to_owned(),
            })
            .inc_by(count);
    }

    pub fn record_analytics_batch(&self, pipeline: &str, result: &str, duration: Duration) {
        self.analytics_batches
            .get_or_create(&AnalyticsLabels {
                pipeline: pipeline.to_owned(),
                result: result.to_owned(),
            })
            .inc();
        self.analytics_batch_duration
            .get_or_create(&AnalyticsRouteLabels {
                pipeline: pipeline.to_owned(),
            })
            .observe(duration.as_secs_f64());
    }

    #[cfg(test)]
    pub fn update_analytics_queue(&self, capacity: usize, depth: usize) {
        self.analytics_queue_capacity.set(capacity as i64);
        self.analytics_queue_depth.set(depth as i64);
    }

    /// Publish the current number of entries sitting in the analytics
    /// outbox column family. Called once at startup for now; the follow-up
    /// outbox forwarder task refreshes it on every drain tick.
    pub fn update_analytics_outbox_depth(&self, entries: usize) {
        self.analytics_outbox_depth_entries
            .set(i64::try_from(entries).unwrap_or(i64::MAX));
    }

    pub fn update_analytics_circuit_state(&self, pipeline: &str, state: i64) {
        self.analytics_circuit_state
            .get_or_create(&AnalyticsRouteLabels {
                pipeline: pipeline.to_owned(),
            })
            .set(state);
    }

    pub fn record_analytics_circuit_transition(&self, pipeline: &str, from: &str, to: &str) {
        self.analytics_circuit_transitions
            .get_or_create(&AnalyticsCircuitTransitionLabels {
                pipeline: pipeline.to_owned(),
                from: from.to_owned(),
                to: to.to_owned(),
            })
            .inc();
    }

    pub fn update_segment_generation_count(&self, generation: &str, count: usize) {
        self.segment_generation_counts
            .get_or_create(&SegmentGenerationLabels {
                generation: generation.to_owned(),
            })
            .set(count as i64);
    }

    pub fn record_auth_decision(&self, stage: &str, result: &str, duration: Duration) {
        if let Some((counter, histogram)) = self.auth_hot.decision(stage, result) {
            counter.inc();
            histogram.observe(duration.as_secs_f64());
            return;
        }
        self.auth_decisions
            .get_or_create(&AuthDecisionLabels {
                stage: stage.to_owned(),
                result: result.to_owned(),
            })
            .inc();
        self.auth_decision_duration
            .get_or_create(&AuthDecisionStageLabels {
                stage: stage.to_owned(),
            })
            .observe(duration.as_secs_f64());
    }

    pub fn record_auth_cache(&self, cache: &str, result: &str) {
        if let Some(counter) = self.auth_hot.cache(cache, result) {
            counter.inc();
            return;
        }
        self.auth_cache
            .get_or_create(&AuthCacheLabels {
                cache: cache.to_owned(),
                result: result.to_owned(),
            })
            .inc();
    }

    pub fn record_auth_backend(
        &self,
        route: &str,
        result: &str,
        status_class: &str,
        error_kind: &str,
        duration: Duration,
    ) {
        self.auth_backend_requests
            .get_or_create(&AuthBackendLabels {
                route: route.to_owned(),
                result: result.to_owned(),
                status_class: status_class.to_owned(),
                error_kind: error_kind.to_owned(),
            })
            .inc();
        self.auth_backend_duration
            .get_or_create(&AuthBackendRouteLabels {
                route: route.to_owned(),
            })
            .observe(duration.as_secs_f64());
    }

    pub fn update_process_memory(&self, resident_bytes: u64, virtual_bytes: u64) {
        self.process_resident_memory_bytes
            .set(resident_bytes as i64);
        self.process_virtual_memory_bytes.set(virtual_bytes as i64);
    }

    pub fn update_process_resident_breakdown(&self, anon_bytes: u64, file_bytes: u64) {
        self.process_resident_anon_bytes.set(anon_bytes as i64);
        self.process_resident_file_bytes.set(file_bytes as i64);
    }

    pub fn update_container_memory(
        &self,
        snapshot: crate::memory::ContainerMemorySnapshot,
        fallback_limit_bytes: u64,
    ) {
        self.container_memory_current_bytes
            .set(snapshot.current_bytes as i64);
        self.container_memory_pressure_bytes
            .set(snapshot.pressure_bytes() as i64);
        self.container_memory_working_set_bytes
            .set(snapshot.working_set_bytes() as i64);
        self.container_memory_reclaimable_inactive_file_bytes
            .set(snapshot.reclaimable_inactive_file_bytes() as i64);
        self.container_memory_limit_bytes
            .set(snapshot.limit_bytes.unwrap_or(fallback_limit_bytes) as i64);
        if let Some(value) = snapshot.anon_bytes {
            self.container_memory_anon_bytes.set(value as i64);
        }
        if let Some(value) = snapshot.file_bytes {
            self.container_memory_file_bytes.set(value as i64);
        }
        if let Some(value) = snapshot.kernel_bytes {
            self.container_memory_kernel_bytes.set(value as i64);
        }
        if let Some(value) = snapshot.slab_reclaimable_bytes {
            self.container_memory_slab_reclaimable_bytes
                .set(value as i64);
        }
        if let Some(value) = snapshot.slab_unreclaimable_bytes {
            self.container_memory_slab_unreclaimable_bytes
                .set(value as i64);
        }
        if let Some(value) = snapshot.inactive_file_bytes {
            self.container_memory_inactive_file_bytes.set(value as i64);
        }
        if let Some(value) = snapshot.shmem_bytes {
            self.container_memory_shmem_bytes.set(value as i64);
        }
        if let Some(value) = snapshot.file_dirty_bytes {
            self.container_memory_file_dirty_bytes.set(value as i64);
        }
        if let Some(value) = snapshot.file_writeback_bytes {
            self.container_memory_file_writeback_bytes.set(value as i64);
        }
        if let Some(value) = snapshot.max_events {
            self.container_memory_max_events.set(value as i64);
        }
        if let Some(value) = snapshot.oom_events {
            self.container_memory_oom_events.set(value as i64);
        }
        if let Some(value) = snapshot.oom_kill_events {
            self.container_memory_oom_kill_events.set(value as i64);
        }
        if let Some(value) = snapshot.workingset_refault_file {
            self.container_memory_workingset_refault_file
                .set(value as i64);
        }
    }

    pub fn update_transient_memory_reserved(&self, reserved_bytes: u64) {
        self.memory_transient_reserved_bytes
            .set(reserved_bytes as i64);
    }

    pub fn update_transient_memory_capacity(
        &self,
        capacity_bytes: u64,
        elastic_capacity_bytes: u64,
    ) {
        self.memory_transient_capacity_bytes
            .set(capacity_bytes as i64);
        self.memory_elastic_transient_capacity_bytes
            .set(elastic_capacity_bytes as i64);
    }

    pub fn update_elastic_transient_reserved(&self, reserved_bytes: u64) {
        self.memory_elastic_transient_reserved_bytes
            .set(reserved_bytes as i64);
    }

    pub fn update_foreground_memory_waiters(&self, waiters: u64) {
        self.foreground_memory_waiters.set(waiters as i64);
    }

    pub fn update_response_stream_pool_capacity(
        &self,
        bytes: usize,
        foreground_bytes: usize,
        degraded_slots: usize,
    ) {
        self.response_stream_pool_capacity_bytes.set(bytes as i64);
        self.response_stream_foreground_pool_capacity_bytes
            .set(foreground_bytes as i64);
        self.response_stream_degraded_slots
            .set(degraded_slots as i64);
    }

    #[cfg(test)]
    pub fn add_response_stream_reservation(&self, protocol: &str, bytes: u64) {
        self.response_stream.reservation(protocol).add(bytes);
    }

    pub fn begin_response_stream_reservation(
        &self,
        protocol: &str,
        bytes: u64,
    ) -> Arc<ResponseStreamReservationMetrics> {
        let reservation = self.response_stream.reservation(protocol);
        reservation.add(bytes);
        reservation
    }

    pub fn add_response_stream_waiter(&self, protocol: &str) {
        match protocol {
            "http" => {
                self.hot_read.http_waiters.inc();
                return;
            }
            "bytestream" => {
                self.hot_read.bytestream_waiters.inc();
                return;
            }
            _ => {}
        }
        self.response_stream_waiters
            .get_or_create(&ResponseStreamProtocolLabels {
                protocol: protocol.to_owned(),
            })
            .inc();
    }

    pub fn remove_response_stream_waiter(&self, protocol: &str) {
        match protocol {
            "http" => {
                self.hot_read.http_waiters.dec();
                return;
            }
            "bytestream" => {
                self.hot_read.bytestream_waiters.dec();
                return;
            }
            _ => {}
        }
        self.response_stream_waiters
            .get_or_create(&ResponseStreamProtocolLabels {
                protocol: protocol.to_owned(),
            })
            .dec();
    }

    pub fn record_response_stream_admission(
        &self,
        protocol: &str,
        outcome: &str,
        duration: Duration,
    ) {
        let hot_metrics = match (protocol, outcome) {
            ("http", "immediate") => Some((
                &self.hot_read.http_immediate_admissions,
                &self.hot_read.http_wait_duration,
            )),
            ("http", "elastic") => Some((
                &self.hot_read.http_elastic_admissions,
                &self.hot_read.http_wait_duration,
            )),
            ("bytestream", "immediate") => Some((
                &self.hot_read.bytestream_immediate_admissions,
                &self.hot_read.bytestream_wait_duration,
            )),
            ("bytestream", "elastic") => Some((
                &self.hot_read.bytestream_elastic_admissions,
                &self.hot_read.bytestream_wait_duration,
            )),
            _ => None,
        };
        if let Some((admissions, wait_duration)) = hot_metrics {
            admissions.inc();
            wait_duration.observe(duration.as_secs_f64());
            return;
        }
        self.response_stream_admissions
            .get_or_create(&ResponseStreamAdmissionLabels {
                protocol: protocol.to_owned(),
                outcome: outcome.to_owned(),
            })
            .inc();
        self.response_stream_wait_duration
            .get_or_create(&ResponseStreamProtocolLabels {
                protocol: protocol.to_owned(),
            })
            .observe(duration.as_secs_f64());
    }

    pub fn update_snapshot_cache(
        &self,
        bytes: usize,
        capacity_bytes: usize,
        namespaces: usize,
        entries: usize,
        nodes: usize,
        served_full_bytes: usize,
    ) {
        self.snapshot_cache_bytes.set(bytes as i64);
        self.snapshot_cache_capacity_bytes
            .set(capacity_bytes as i64);
        self.snapshot_cache_namespaces.set(namespaces as i64);
        self.snapshot_cache_entries.set(entries as i64);
        self.snapshot_cache_nodes.set(nodes as i64);
        self.snapshot_cache_served_full_bytes
            .set(served_full_bytes as i64);
    }

    pub fn update_jemalloc_stats(
        &self,
        allocated_bytes: u64,
        resident_bytes: u64,
        retained_bytes: u64,
    ) {
        self.jemalloc_allocated_bytes.set(allocated_bytes as i64);
        self.jemalloc_resident_bytes.set(resident_bytes as i64);
        self.jemalloc_retained_bytes.set(retained_bytes as i64);
    }

    pub fn update_rocksdb_memory(
        &self,
        block_cache_usage_bytes: u64,
        block_cache_pinned_usage_bytes: u64,
        block_cache_capacity_bytes: u64,
        write_buffer_usage_bytes: u64,
        write_buffer_capacity_bytes: u64,
    ) {
        self.rocksdb_block_cache_usage_bytes
            .set(block_cache_usage_bytes as i64);
        self.rocksdb_block_cache_pinned_usage_bytes
            .set(block_cache_pinned_usage_bytes as i64);
        self.rocksdb_block_cache_capacity_bytes
            .set(block_cache_capacity_bytes as i64);
        self.rocksdb_write_buffer_usage_bytes
            .set(write_buffer_usage_bytes as i64);
        self.rocksdb_write_buffer_capacity_bytes
            .set(write_buffer_capacity_bytes as i64);
    }

    pub fn update_memory_pressure_state(&self, state: i64) {
        self.memory_pressure_state.set(state);
    }

    pub fn update_memory_limits(&self, soft_limit_bytes: u64, hard_limit_bytes: u64) {
        self.memory_soft_limit_bytes.set(soft_limit_bytes as i64);
        self.memory_hard_limit_bytes.set(hard_limit_bytes as i64);
    }

    /// Publishes the reclaim protection the orchestrator granted this
    /// container. Both zero means the node's memory request is a scheduling
    /// promise only and nothing stops reclaim taking its floor away.
    pub fn update_memory_protection(&self, min_bytes: u64, low_bytes: u64) {
        self.memory_protection_min_bytes.set(min_bytes as i64);
        self.memory_protection_low_bytes.set(low_bytes as i64);
    }

    pub fn record_memory_pressure_transition(&self, from: &str, to: &str) {
        self.memory_pressure_transitions
            .get_or_create(&MemoryPressureTransitionLabels {
                from: from.to_owned(),
                to: to.to_owned(),
            })
            .inc();
    }

    pub fn update_background_work_paused(&self, worker: &str, paused: bool) {
        self.background_work_paused
            .get_or_create(&BackgroundWorkerLabels {
                worker: worker.to_owned(),
            })
            .set(if paused { 1 } else { 0 });
    }

    pub fn record_memory_action(&self, action: &str) {
        self.memory_actions
            .get_or_create(&MemoryActionLabels {
                action: action.to_owned(),
            })
            .inc();
    }

    pub fn record_memory_action_bytes(&self, action: &str, bytes: u64) {
        self.memory_action_bytes
            .get_or_create(&MemoryActionLabels {
                action: action.to_owned(),
            })
            .inc_by(bytes);
    }

    pub fn update_runtime_state(
        &self,
        traffic_state: i64,
        ready: bool,
        draining: bool,
        initial_discovery_completed: bool,
        writer_lock_owned: bool,
    ) {
        self.traffic_state.set(traffic_state);
        self.ready_state.set(if ready { 1 } else { 0 });
        self.drain_state.set(if draining { 1 } else { 0 });
        self.initial_discovery_completed
            .set(if initial_discovery_completed { 1 } else { 0 });
        self.writer_lock_owned
            .set(if writer_lock_owned { 1 } else { 0 });
    }

    pub fn update_membership_generation(&self, generation: u64) {
        self.membership_generation
            .set(i64::try_from(generation).unwrap_or(i64::MAX));
    }

    pub fn record_membership_peer_changes(&self, change: &str, count: usize) {
        if count == 0 {
            return;
        }
        self.membership_peer_changes
            .get_or_create(&MembershipChangeLabels {
                change: change.to_owned(),
            })
            .inc_by(count as u64);
    }

    pub fn record_writer_lock_acquire_failure(&self) {
        self.writer_lock_acquire_failures.inc();
    }

    pub fn record_mmap_partial_page_exemption(&self) {
        self.mmap_partial_page_exemptions.inc();
    }

    pub fn update_promotion_queue_depth(&self, depth: usize) {
        self.promotion_queue_depth.set(depth as i64);
    }

    pub fn record_promotion_failure(&self) {
        self.promotion_failures.inc();
    }

    pub fn rollout_metrics_snapshot(&self) -> RolloutMetricsSnapshot {
        RolloutMetricsSnapshot {
            fd_timeout_count: self
                .rollout_snapshot
                .fd_timeout_count
                .load(Ordering::Relaxed),
            peer_connection_failure_count: self
                .rollout_snapshot
                .peer_connection_failure_count
                .load(Ordering::Relaxed),
        }
    }

    pub fn record_startup_phase(&self, phase: i64) {
        self.startup_recovery_phase.set(phase);
    }

    pub fn record_startup_progress_timestamp(&self, timestamp: i64) {
        self.startup_recovery_last_progress_timestamp_seconds
            .set(timestamp);
    }

    pub fn record_startup_work(&self, committed: bool) {
        if committed {
            self.startup_recovery_committed_batches.inc();
        } else {
            self.startup_recovery_completed_pages.inc();
        }
    }

    pub fn render(&self) -> String {
        let mut encoded = String::new();
        let registry = self.registry.lock().expect("metrics registry poisoned");
        encode(&mut encoded, &registry).expect("failed to encode metrics");
        encoded
    }
}

const INTERNAL_BACKFILL_ROUTE_PREFIX: &str = "/_internal/backfill/";

// Cap on distinct `peer` label values for the bodies-request counter, sized
// well above any real mesh's peer count. See
// [`Metrics::record_backfill_bodies_peer_request`].
const BACKFILL_BODIES_PEER_LABEL_CAPACITY: usize = 64;
const BACKFILL_BODIES_PEER_LABEL_OTHER: &str = "other";

fn records_public_http_metrics(route: &str) -> bool {
    !matches!(
        route,
        "/up" | "/ready" | "/status/rollout" | "/metrics" | "/_unmatched"
    ) && !route.starts_with("/_internal/")
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct HttpRequestLabels {
    route: Cow<'static, str>,
    status: u16,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct InternalBackfillRouteLabels {
    route: Cow<'static, str>,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct BackfillBodiesPeerLabels {
    peer: String,
    outcome: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct BackfillDecisionLabels {
    decision: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct BackfillBodyOutcomeLabels {
    outcome: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct BackfillRetryLabels {
    class: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct BackfillPassEventLabels {
    event: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct BackfillPassPeerLabels {
    peer: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct SyncPeerLabels {
    peer: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct SyncRegionLabels {
    region: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct SyncReasonLabels {
    reason: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct SyncLinkLabels {
    link: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct GatewayRoleLabels {
    state: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct HttpExceptionLabels {
    route: Cow<'static, str>,
    kind: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq)]
struct PublicRequestLatencyLabels {
    transport: String,
    route: String,
}

impl EncodeLabelSet for PublicRequestLatencyLabels {
    fn encode(&self, encoder: &mut LabelSetEncoder) -> Result<(), std::fmt::Error> {
        // Collectors can thin upgraded pods without losing old pods' buckets.
        [
            ("transport", self.transport.as_str()),
            ("route", self.route.as_str()),
            ("latency_aggregate", "true"),
        ]
        .encode(encoder)
    }
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct PublicTransportLatencyLabels {
    transport: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ReapiChunkingEventLabels {
    operation: String,
    outcome: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ReapiChunkingBytesLabels {
    kind: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ArtifactOpLabels {
    producer: String,
    result: String,
}

/// Segment refreshes carry the triggering RPC alongside the producer so the
/// read-time write amplification each REAPI read path adds is separable from
/// serve-path promotion. `ArtifactOpLabels` is shared with eviction and other
/// artifact counters that have no trigger, hence the dedicated pair.
#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct SegmentRefreshLabels {
    producer: String,
    result: String,
    trigger: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct SegmentRefreshRouteLabels {
    producer: String,
    trigger: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct RefreshTriggerLabels {
    trigger: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ArtifactServingPathLabels {
    path: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ArtifactRouteLabels {
    producer: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ReplicationLabels {
    target: String,
    operation: String,
    result: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ReplicationRouteLabels {
    operation: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ReplicationApplyLabels {
    source: String,
    item_type: String,
    outcome: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct MultipartLabels {
    result: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct CapacityShedLabels {
    kind: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct FileDescriptorWaitLabels {
    result: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct FileOperationLabels {
    operation: String,
    result: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct FileOperationRouteLabels {
    operation: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct BuildInfoLabels {
    version: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct NodeInfoLabels {
    region: String,
    tenant_id: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct NodeGeoLabels {
    region: String,
    tenant_id: String,
    country: String,
    subdivision: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ManifestIndexResultLabels {
    result: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ManifestCacheLookupLabels {
    result: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ManifestCacheAdmissionLabels {
    result: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ManifestCacheEvictionLabels {
    reason: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct SegmentHandleCacheLookupLabels {
    result: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct SegmentHandleEvictionLabels {
    reason: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct SegmentGenerationLabels {
    generation: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct DataDirComponentLabels {
    component: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct AuthDecisionLabels {
    stage: String,
    result: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct AuthDecisionStageLabels {
    stage: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct AuthCacheLabels {
    cache: String,
    result: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct AuthBackendLabels {
    route: String,
    result: String,
    status_class: String,
    error_kind: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct AuthBackendRouteLabels {
    route: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct AnalyticsLabels {
    pipeline: String,
    result: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct AnalyticsRouteLabels {
    pipeline: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct AnalyticsCircuitTransitionLabels {
    pipeline: String,
    from: String,
    to: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct MemoryPressureTransitionLabels {
    from: String,
    to: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct BackgroundWorkerLabels {
    worker: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct PeerDialRefusalLabels {
    mode: String,
    reason: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct MemoryActionLabels {
    action: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ResponseStreamProtocolLabels {
    protocol: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct MultipartAdmissionLabels {
    outcome: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct ResponseStreamAdmissionLabels {
    protocol: String,
    outcome: String,
}

#[derive(Clone, Debug, Hash, PartialEq, Eq, EncodeLabelSet)]
struct MembershipChangeLabels {
    change: String,
}

#[cfg(test)]
mod tests {
    #[test]
    fn every_shed_kind_is_published_before_the_first_shed() {
        // The alert and dashboard queries select the response-stream kind and
        // fall back to counting bare 429s wherever that series is missing, so
        // a fleet running both images reads correctly. That fallback is only
        // safe while "series missing" means "old image" — a new pod that
        // published the series lazily would be read as an old one and have its
        // write sheds counted as read sheds.
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let rendered = metrics.render();

        for kind in shed_kind::ALL {
            assert!(
                rendered
                    .lines()
                    .any(|line| line.starts_with("kura_capacity_sheds_total")
                        && line.contains(&format!("kind=\"{kind}\""))),
                "{kind} is missing from a freshly constructed registry:\n{rendered}"
            );
        }
    }

    use super::*;

    #[test]
    fn metrics_handle_is_one_shared_reference() {
        assert_eq!(
            std::mem::size_of::<Metrics>(),
            std::mem::size_of::<Arc<MetricsInner>>()
        );
    }

    // A damped REAPI action-cache refresh shares the write path's cardinality
    // and its request rate, so it gets a pre-created counter like the applied
    // write rather than the label-allocating Family lookup, and it never
    // reaches write_bytes or the size histogram.
    #[test]
    fn damped_reapi_writes_use_a_registered_counter_without_bytes() {
        let metrics = Metrics::new("eu-west".into(), "acme".into());
        metrics.record_artifact_write(ArtifactProducer::Reapi, "damped", 0);

        let rendered = metrics.render();
        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_artifact_writes_total")
                && line.contains("producer=\"reapi\"")
                && line.contains("result=\"damped\"")
                && line.ends_with(" 1")
        }));
        assert!(
            !rendered.lines().any(|line| {
                line.starts_with("kura_artifact_write_bytes_total") && line.contains("damped")
            }),
            "a damped refresh stored nothing, so it books no throughput"
        );
        assert!(
            rendered.lines().any(|line| {
                line.starts_with("kura_artifact_write_size_bytes_count")
                    && line.contains("producer=\"reapi\"")
                    && line.ends_with(" 0")
            }),
            "a damped refresh must not land in the stored-size distribution"
        );
    }

    #[test]
    #[ignore = "performance benchmark run manually"]
    fn metrics_shared_inner_clone_benchmark() {
        const ITERATIONS: usize = 1_000_000;
        const SAMPLES: usize = 8;

        let metrics = Metrics::new("benchmark".into(), "benchmark".into());
        let mut rates = Vec::with_capacity(SAMPLES - 1);
        for sample in 0..SAMPLES {
            let started_at = std::time::Instant::now();
            for _ in 0..ITERATIONS {
                std::hint::black_box(metrics.clone());
            }
            if sample > 0 {
                rates.push(ITERATIONS as f64 / started_at.elapsed().as_secs_f64());
            }
        }
        rates.sort_by(f64::total_cmp);
        println!(
            "METRIC metrics_clone_per_second={:.3}",
            rates[rates.len() / 2]
        );
    }

    #[test]
    #[ignore = "performance benchmark run manually"]
    fn http_metric_borrowed_route_benchmark() {
        const ITERATIONS: usize = 1_000_000;
        const SAMPLE_COUNT: usize = 9;
        const ROUTE: &str = "/api/cache/cas/{id}";

        fn measure(borrowed: bool) -> Duration {
            let metrics = Metrics::new("benchmark".into(), "benchmark".into());
            metrics.record_http(ROUTE, StatusCode::OK, Duration::ZERO);
            let started_at = std::time::Instant::now();
            for _ in 0..ITERATIONS {
                if borrowed {
                    metrics.record_http(ROUTE, StatusCode::OK, Duration::ZERO);
                } else {
                    let route = ROUTE.to_owned();
                    metrics
                        .http_requests
                        .get_or_create(&HttpRequestLabels {
                            route: Cow::Owned(route.clone()),
                            status: StatusCode::OK.as_u16(),
                        })
                        .inc();
                    if records_public_http_metrics(&route) {
                        metrics.http_request_duration.observe(0.0);
                    }
                }
            }
            started_at.elapsed()
        }

        let mut speedups = Vec::with_capacity(SAMPLE_COUNT - 1);
        for sample in 0..SAMPLE_COUNT {
            let (baseline, candidate) = if sample % 2 == 0 {
                (measure(false), measure(true))
            } else {
                let candidate = measure(true);
                let baseline = measure(false);
                (baseline, candidate)
            };
            if sample > 0 {
                speedups.push(baseline.as_secs_f64() / candidate.as_secs_f64());
            }
        }
        speedups.sort_by(f64::total_cmp);
        println!(
            "HTTP metric borrowed route benchmark: speedup={:.6}",
            speedups[speedups.len() / 2]
        );
    }

    #[test]
    fn public_http_metrics_exclude_probes_internal_and_unmatched_routes() {
        assert!(records_public_http_metrics("/api/cache/cas/{id}"));
        assert!(!records_public_http_metrics("/up"));
        assert!(!records_public_http_metrics("/metrics"));
        assert!(!records_public_http_metrics("/_internal/status"));
        assert!(!records_public_http_metrics("/_unmatched"));
    }

    #[test]
    fn backfill_bodies_peer_labels_beyond_the_capacity_fold_into_other() {
        let metrics = Metrics::new("eu-west".into(), "acme".into());
        for index in 0..BACKFILL_BODIES_PEER_LABEL_CAPACITY + 3 {
            metrics.record_backfill_bodies_peer_request(&format!("peer-{index}"), "ok");
        }
        // An already-seen identity keeps its own series after the fold cut.
        metrics.record_backfill_bodies_peer_request("peer-0", "ok");

        let rendered = metrics.render();
        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_backfill_bodies_peer_requests_total")
                && line.contains("peer=\"peer-0\"")
                && line.ends_with(" 2")
        }));
        let over_capacity = format!("peer=\"peer-{BACKFILL_BODIES_PEER_LABEL_CAPACITY}\"");
        assert!(
            !rendered.contains(&over_capacity),
            "identities beyond the capacity must not mint their own series"
        );
        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_backfill_bodies_peer_requests_total")
                && line.contains("peer=\"other\"")
                && line.ends_with(" 3")
        }));
    }

    #[test]
    fn internal_backfill_routes_record_route_labeled_durations() {
        let metrics = Metrics::new("eu-west".into(), "acme".into());
        metrics.record_http(
            "/_internal/backfill/entries",
            StatusCode::OK,
            Duration::from_millis(10),
        );
        metrics.record_http(
            "/_internal/status",
            StatusCode::OK,
            Duration::from_millis(10),
        );

        let rendered = metrics.render();

        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_internal_backfill_http_request_duration_seconds_count")
                && line.contains("route=\"/_internal/backfill/entries\"")
        }));
        assert!(
            rendered
                .lines()
                .filter(|line| {
                    line.starts_with("kura_internal_backfill_http_request_duration_seconds")
                })
                .all(|line| !line.contains("/_internal/status"))
        );
    }

    #[test]
    fn module_write_sizes_are_bucketed_by_producer_alone() {
        let metrics = Metrics::new("eu-west".into(), "acme".into());
        metrics.record_artifact_write(ArtifactProducer::Module, "ok", 21 * 1024 * 1024);
        metrics.record_artifact_write(ArtifactProducer::Module, "error", 0);

        let rendered = metrics.render();
        let lines: Vec<&str> = rendered
            .lines()
            .filter(|line| line.starts_with("kura_artifact_write_size_bytes"))
            .collect();

        assert!(
            lines
                .iter()
                .any(|line| line.contains("producer=\"module\""))
        );
        // A failed write carries no payload, so it must not land in the zero
        // bucket and drag the quantiles that size the staging reserve down.
        assert!(lines.iter().any(
            |line| line.starts_with("kura_artifact_write_size_bytes_count") && line.ends_with(" 1")
        ));
        // The June 2026 series blowup came from a high-cardinality label on a
        // Kura histogram; the size distribution stays producer-scoped.
        assert!(lines.iter().all(|line| !line.contains("tenant")
            && !line.contains("namespace")
            && !line.contains("result=")));
    }

    #[test]
    fn successful_reapi_writes_use_the_registered_metric_series() {
        let metrics = Metrics::new("eu-west".into(), "acme".into());
        metrics.record_artifact_write(ArtifactProducer::Reapi, "ok", 262_144);

        let rendered = metrics.render();
        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_artifact_writes_total")
                && line.contains("producer=\"reapi\"")
                && line.contains("result=\"ok\"")
                && line.ends_with(" 1")
        }));
        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_artifact_write_bytes_total")
                && line.contains("producer=\"reapi\"")
                && line.contains("result=\"ok\"")
                && line.ends_with(" 262144")
        }));
        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_artifact_write_size_bytes_count")
                && line.contains("producer=\"reapi\"")
                && line.ends_with(" 1")
        }));
    }

    #[test]
    #[ignore = "performance benchmark run manually"]
    fn http_response_admission_metric_handles_benchmark() {
        const WORKERS: usize = 8;
        const ITERATIONS_PER_WORKER: usize = 100_000;
        const SAMPLES: usize = 7;

        let measure = |direct_handles: bool| {
            let metrics = Arc::new(Metrics::new("benchmark".into(), "benchmark".into()));
            let barrier = Arc::new(std::sync::Barrier::new(WORKERS + 1));
            let started_at = std::thread::scope(|scope| {
                for _ in 0..WORKERS {
                    let metrics = metrics.clone();
                    let barrier = barrier.clone();
                    scope.spawn(move || {
                        barrier.wait();
                        for _ in 0..ITERATIONS_PER_WORKER {
                            if direct_handles {
                                metrics.record_response_stream_admission(
                                    "http",
                                    "immediate",
                                    Duration::ZERO,
                                );
                            } else {
                                metrics
                                    .response_stream_admissions
                                    .get_or_create(&ResponseStreamAdmissionLabels {
                                        protocol: "http".to_owned(),
                                        outcome: "immediate".to_owned(),
                                    })
                                    .inc();
                                metrics
                                    .response_stream_wait_duration
                                    .get_or_create(&ResponseStreamProtocolLabels {
                                        protocol: "http".to_owned(),
                                    })
                                    .observe(0.0);
                            }
                        }
                    });
                }
                barrier.wait();
                std::time::Instant::now()
            });
            (WORKERS * ITERATIONS_PER_WORKER) as f64 / started_at.elapsed().as_secs_f64()
        };

        let mut baseline_rates = Vec::with_capacity(SAMPLES - 1);
        let mut candidate_rates = Vec::with_capacity(SAMPLES - 1);
        let mut speedups = Vec::with_capacity(SAMPLES - 1);
        for sample in 0..SAMPLES {
            let baseline_first = sample % 2 == 0;
            let first = measure(!baseline_first);
            let second = measure(baseline_first);
            if sample > 0 {
                let (baseline, candidate) = if baseline_first {
                    (first, second)
                } else {
                    (second, first)
                };
                baseline_rates.push(baseline);
                candidate_rates.push(candidate);
                speedups.push(candidate / baseline);
            }
        }
        baseline_rates.sort_by(f64::total_cmp);
        candidate_rates.sort_by(f64::total_cmp);
        speedups.sort_by(f64::total_cmp);

        println!(
            "METRIC http_response_admission_metric_speedup_ratio={:.6}",
            speedups[0]
        );
        println!(
            "METRIC family_lookup_admissions_per_second={:.3}",
            baseline_rates[baseline_rates.len() / 2]
        );
        println!(
            "METRIC resolved_handle_admissions_per_second={:.3}",
            candidate_rates[candidate_rates.len() / 2]
        );
        println!(
            "METRIC maximum_paired_speedup_ratio={:.6}",
            speedups[speedups.len() - 1]
        );
    }

    #[test]
    #[ignore = "performance benchmark run manually"]
    fn response_waiter_metric_handles_benchmark() {
        const WORKERS: usize = 8;
        const ITERATIONS_PER_WORKER: usize = 100_000;
        const SAMPLES: usize = 7;

        let measure = |direct_handle: bool| {
            let metrics = Arc::new(Metrics::new("benchmark".into(), "benchmark".into()));
            let barrier = Arc::new(std::sync::Barrier::new(WORKERS + 1));
            let started_at = std::thread::scope(|scope| {
                for _ in 0..WORKERS {
                    let metrics = metrics.clone();
                    let barrier = barrier.clone();
                    scope.spawn(move || {
                        barrier.wait();
                        for _ in 0..ITERATIONS_PER_WORKER {
                            if direct_handle {
                                metrics.add_response_stream_waiter("http");
                                metrics.remove_response_stream_waiter("http");
                            } else {
                                for delta in [1, -1] {
                                    let waiters = metrics.response_stream_waiters.get_or_create(
                                        &ResponseStreamProtocolLabels {
                                            protocol: "http".to_owned(),
                                        },
                                    );
                                    if delta > 0 {
                                        waiters.inc();
                                    } else {
                                        waiters.dec();
                                    }
                                }
                            }
                        }
                    });
                }
                barrier.wait();
                std::time::Instant::now()
            });
            (WORKERS * ITERATIONS_PER_WORKER) as f64 / started_at.elapsed().as_secs_f64()
        };

        let mut baseline_rates = Vec::with_capacity(SAMPLES - 1);
        let mut candidate_rates = Vec::with_capacity(SAMPLES - 1);
        let mut speedups = Vec::with_capacity(SAMPLES - 1);
        for sample in 0..SAMPLES {
            let baseline_first = sample % 2 == 0;
            let first = measure(!baseline_first);
            let second = measure(baseline_first);
            if sample > 0 {
                let (baseline, candidate) = if baseline_first {
                    (first, second)
                } else {
                    (second, first)
                };
                baseline_rates.push(baseline);
                candidate_rates.push(candidate);
                speedups.push(candidate / baseline);
            }
        }
        baseline_rates.sort_by(f64::total_cmp);
        candidate_rates.sort_by(f64::total_cmp);
        speedups.sort_by(f64::total_cmp);

        println!(
            "METRIC response_waiter_metric_speedup_ratio={:.6}",
            speedups[0]
        );
        println!(
            "METRIC family_lookup_waiter_cycles_per_second={:.3}",
            baseline_rates[baseline_rates.len() / 2]
        );
        println!(
            "METRIC resolved_handle_waiter_cycles_per_second={:.3}",
            candidate_rates[candidate_rates.len() / 2]
        );
        println!(
            "METRIC maximum_paired_speedup_ratio={:.6}",
            speedups[speedups.len() - 1]
        );
    }

    #[test]
    fn fixed_auth_metrics_use_the_registered_series() {
        let metrics = Metrics::new("eu-west".into(), "acme".into());
        metrics.record_auth_cache("access", "hit");
        metrics.record_auth_decision("decide", "allow", Duration::from_millis(2));

        let rendered = metrics.render();
        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_auth_cache_total")
                && line.contains("cache=\"access\"")
                && line.contains("result=\"hit\"")
                && line.ends_with(" 1")
        }));
        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_auth_decisions_total")
                && line.contains("stage=\"decide\"")
                && line.contains("result=\"allow\"")
                && line.ends_with(" 1")
        }));
        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_auth_decision_duration_seconds_count")
                && line.contains("stage=\"decide\"")
                && line.ends_with(" 1")
        }));
    }

    #[test]
    #[ignore = "performance benchmark run manually"]
    fn auth_metric_direct_handles_benchmark() {
        const WORKERS: usize = 8;
        const ITERATIONS_PER_WORKER: usize = 250_000;
        const SAMPLES: usize = 6;

        let measure = |direct_handles: bool| {
            let metrics = Arc::new(Metrics::new("benchmark".into(), "benchmark".into()));
            let barrier = Arc::new(std::sync::Barrier::new(WORKERS + 1));
            let started_at = std::thread::scope(|scope| {
                for _ in 0..WORKERS {
                    let metrics = metrics.clone();
                    let barrier = barrier.clone();
                    scope.spawn(move || {
                        barrier.wait();
                        for _ in 0..ITERATIONS_PER_WORKER {
                            if direct_handles {
                                metrics.record_auth_cache("access", "hit");
                                metrics.record_auth_decision(
                                    "decide",
                                    "allow",
                                    Duration::from_micros(10),
                                );
                            } else {
                                metrics
                                    .auth_cache
                                    .get_or_create(&AuthCacheLabels {
                                        cache: "access".to_owned(),
                                        result: "hit".to_owned(),
                                    })
                                    .inc();
                                metrics
                                    .auth_decisions
                                    .get_or_create(&AuthDecisionLabels {
                                        stage: "decide".to_owned(),
                                        result: "allow".to_owned(),
                                    })
                                    .inc();
                                metrics
                                    .auth_decision_duration
                                    .get_or_create(&AuthDecisionStageLabels {
                                        stage: "decide".to_owned(),
                                    })
                                    .observe(0.000_01);
                            }
                        }
                    });
                }
                barrier.wait();
                std::time::Instant::now()
            });
            let operations = (WORKERS * ITERATIONS_PER_WORKER) as f64;
            operations / started_at.elapsed().as_secs_f64()
        };

        let mut baseline_rates = Vec::with_capacity(SAMPLES - 1);
        let mut candidate_rates = Vec::with_capacity(SAMPLES - 1);
        let mut speedups = Vec::with_capacity(SAMPLES - 1);
        for sample in 0..SAMPLES {
            let (baseline, candidate) = if sample % 2 == 0 {
                (measure(false), measure(true))
            } else {
                let candidate = measure(true);
                (measure(false), candidate)
            };
            if sample > 0 {
                baseline_rates.push(baseline);
                candidate_rates.push(candidate);
                speedups.push(candidate / baseline);
            }
        }
        baseline_rates.sort_by(f64::total_cmp);
        candidate_rates.sort_by(f64::total_cmp);
        speedups.sort_by(f64::total_cmp);
        let median = speedups.len() / 2;

        println!(
            "METRIC auth_cache_hit_metrics_baseline_per_second={:.3}",
            baseline_rates[median]
        );
        println!(
            "METRIC auth_cache_hit_metrics_candidate_per_second={:.3}",
            candidate_rates[median]
        );
        println!(
            "METRIC auth_cache_hit_speedup_ratio={:.6}",
            speedups[median]
        );
    }

    #[test]
    #[ignore = "performance benchmark run manually"]
    fn successful_reapi_write_metrics_direct_handles_benchmark() {
        const ITERATIONS: usize = 500_000;
        const SAMPLES: usize = 8;
        const BYTES: u64 = 262_144;

        let measure = |direct_handles: bool| {
            let metrics = Metrics::new("benchmark".into(), "benchmark".into());
            let started_at = std::time::Instant::now();
            for _ in 0..ITERATIONS {
                if direct_handles {
                    metrics.record_artifact_write(ArtifactProducer::Reapi, "ok", BYTES);
                } else {
                    let labels = ArtifactOpLabels {
                        producer: "reapi".to_owned(),
                        result: "ok".to_owned(),
                    };
                    metrics.artifact_writes.get_or_create(&labels).inc();
                    metrics
                        .artifact_write_bytes
                        .get_or_create(&labels)
                        .inc_by(BYTES);
                    metrics
                        .artifact_write_size_bytes
                        .get_or_create(&ArtifactRouteLabels {
                            producer: "reapi".to_owned(),
                        })
                        .observe(BYTES as f64);
                }
            }
            ITERATIONS as f64 / started_at.elapsed().as_secs_f64()
        };

        let mut baseline_rates = Vec::with_capacity(SAMPLES - 1);
        let mut candidate_rates = Vec::with_capacity(SAMPLES - 1);
        let mut speedups = Vec::with_capacity(SAMPLES - 1);
        for sample in 0..SAMPLES {
            let (baseline, candidate) = if sample % 2 == 0 {
                (measure(false), measure(true))
            } else {
                let candidate = measure(true);
                (measure(false), candidate)
            };
            if sample > 0 {
                baseline_rates.push(baseline);
                candidate_rates.push(candidate);
                speedups.push(candidate / baseline);
            }
        }
        baseline_rates.sort_by(f64::total_cmp);
        candidate_rates.sort_by(f64::total_cmp);
        speedups.sort_by(f64::total_cmp);
        let median = speedups.len() / 2;

        println!(
            "METRIC reapi_write_metrics_baseline_per_second={:.3}",
            baseline_rates[median]
        );
        println!(
            "METRIC reapi_write_metrics_candidate_per_second={:.3}",
            candidate_rates[median]
        );
        println!(
            "METRIC reapi_write_metrics_speedup_ratio={:.6}",
            speedups[median]
        );
    }

    #[test]
    fn public_latency_aggregate_covers_cached_and_dynamic_routes_once() {
        let metrics = Metrics::new("eu-west".into(), "acme".into());
        let requests = [
            ("grpc", "/google.bytestream.ByteStream/Read", 3),
            ("grpc", "/google.bytestream.ByteStream/Write", 5),
            (
                "grpc",
                "/build.bazel.remote.execution.v2.ContentAddressableStorage/FindMissingBlobs",
                7,
            ),
            (
                "grpc",
                "/build.bazel.remote.execution.v2.ContentAddressableStorage/SplitBlob",
                11,
            ),
            ("http", "/api/cache/module/:hash", 13),
            ("http", "/api/cache/cas/:hash", 17),
            ("other", "/future/public/route", 19),
        ];
        for (transport, route, milliseconds) in requests {
            metrics.observe_public_request_latency(
                transport,
                route,
                Duration::from_millis(milliseconds),
            );
        }
        let rendered = metrics.render();
        for (transport, count, sum) in [("grpc", 4, 0.026), ("http", 2, 0.03), ("other", 1, 0.019)]
        {
            let count_line = rendered
                .lines()
                .find(|line| {
                    line.starts_with("kura_public_request_latency_by_transport_seconds_count")
                        && line.contains(&format!("transport=\"{transport}\""))
                })
                .unwrap();
            assert!(count_line.ends_with(&format!(" {count}")));
            assert!(!count_line.contains("route="));
            let sum_line = rendered
                .lines()
                .find(|line| {
                    line.starts_with("kura_public_request_latency_by_transport_seconds_sum")
                        && line.contains(&format!("transport=\"{transport}\""))
                })
                .unwrap();
            let actual: f64 = sum_line.split_whitespace().last().unwrap().parse().unwrap();
            assert!((actual - sum).abs() < 1e-12);
        }
        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_public_request_latency_seconds_count")
                && line.contains("route=\"/api/cache/cas/:hash\"")
                && line.contains("latency_aggregate=\"true\"")
                && line.ends_with(" 1")
        }));
    }

    #[test]
    fn public_latency_aggregate_preserves_concurrent_observations() {
        let metrics = Metrics::new("eu-west".into(), "acme".into());
        std::thread::scope(|scope| {
            for route in [
                "/google.bytestream.ByteStream/Read",
                "/google.bytestream.ByteStream/Write",
            ] {
                let metrics = metrics.clone();
                scope.spawn(move || {
                    for _ in 0..1_000 {
                        metrics.observe_public_request_latency(
                            "grpc",
                            route,
                            Duration::from_millis(1),
                        );
                    }
                });
            }
        });
        assert!(metrics.render().lines().any(|line| {
            line.starts_with("kura_public_request_latency_by_transport_seconds_count")
                && line.contains("transport=\"grpc\"")
                && line.ends_with(" 2000")
        }));
    }

    #[test]
    fn bytestream_write_latency_uses_the_registered_metric_series() {
        let metrics = Metrics::new("eu-west".into(), "acme".into());
        metrics.observe_public_request_latency(
            "grpc",
            "/google.bytestream.ByteStream/Write",
            Duration::from_millis(3),
        );

        let rendered = metrics.render();
        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_public_request_latency_seconds_count")
                && line.contains("transport=\"grpc\"")
                && line.contains("route=\"/google.bytestream.ByteStream/Write\"")
                && line.ends_with(" 1")
        }));
    }

    #[test]
    fn metadata_latency_uses_the_registered_metric_series() {
        let metrics = Metrics::new("eu-west".into(), "acme".into());
        metrics.observe_public_request_latency(
            "grpc",
            "/build.bazel.remote.execution.v2.ContentAddressableStorage/FindMissingBlobs",
            Duration::from_millis(3),
        );

        let rendered = metrics.render();
        assert!(rendered.lines().any(|line| {
            line.starts_with("kura_public_request_latency_seconds_count")
                && line.contains("transport=\"grpc\"")
                && line.contains("route=\"/build.bazel.remote.execution.v2.ContentAddressableStorage/FindMissingBlobs\"")
                && line.ends_with(" 1")
        }));
    }

    #[test]
    #[ignore = "performance benchmark run manually"]
    fn metadata_latency_direct_handle_benchmark() {
        const ITERATIONS: usize = 500_000;
        const SAMPLES: usize = 8;
        const ROUTE: &str =
            "/build.bazel.remote.execution.v2.ContentAddressableStorage/FindMissingBlobs";

        let measure = |direct_handle: bool| {
            let metrics = Metrics::new("benchmark".into(), "benchmark".into());
            metrics.observe_public_request_latency("grpc", ROUTE, Duration::ZERO);
            let started_at = std::time::Instant::now();
            for _ in 0..ITERATIONS {
                if direct_handle {
                    metrics.observe_public_request_latency("grpc", ROUTE, Duration::ZERO);
                } else {
                    metrics
                        .public_request_latency
                        .get_or_create(&PublicRequestLatencyLabels {
                            transport: "grpc".to_owned(),
                            route: ROUTE.to_owned(),
                        })
                        .observe(0.0);
                }
            }
            ITERATIONS as f64 / started_at.elapsed().as_secs_f64()
        };

        let mut baseline_rates = Vec::with_capacity(SAMPLES - 1);
        let mut candidate_rates = Vec::with_capacity(SAMPLES - 1);
        let mut speedups = Vec::with_capacity(SAMPLES - 1);
        for sample in 0..SAMPLES {
            let (baseline, candidate) = if sample % 2 == 0 {
                (measure(false), measure(true))
            } else {
                let candidate = measure(true);
                (measure(false), candidate)
            };
            if sample > 0 {
                baseline_rates.push(baseline);
                candidate_rates.push(candidate);
                speedups.push(candidate / baseline);
            }
        }
        baseline_rates.sort_by(f64::total_cmp);
        candidate_rates.sort_by(f64::total_cmp);
        speedups.sort_by(f64::total_cmp);
        let median = speedups.len() / 2;

        println!(
            "METRIC reapi_metadata_latency_baseline_per_second={:.3}",
            baseline_rates[median]
        );
        println!(
            "METRIC reapi_metadata_latency_candidate_per_second={:.3}",
            candidate_rates[median]
        );
        println!(
            "METRIC reapi_metadata_latency_speedup_ratio={:.6}",
            speedups[median]
        );
    }

    #[test]
    #[ignore = "performance benchmark run manually"]
    fn bytestream_write_latency_direct_handle_benchmark() {
        const ITERATIONS: usize = 500_000;
        const SAMPLES: usize = 8;
        const ROUTE: &str = "/google.bytestream.ByteStream/Write";

        let measure = |direct_handle: bool| {
            let metrics = Metrics::new("benchmark".into(), "benchmark".into());
            let started_at = std::time::Instant::now();
            for _ in 0..ITERATIONS {
                if direct_handle {
                    metrics.observe_public_request_latency("grpc", ROUTE, Duration::ZERO);
                } else {
                    metrics
                        .public_request_latency
                        .get_or_create(&PublicRequestLatencyLabels {
                            transport: "grpc".to_owned(),
                            route: ROUTE.to_owned(),
                        })
                        .observe(0.0);
                }
            }
            ITERATIONS as f64 / started_at.elapsed().as_secs_f64()
        };

        let mut baseline_rates = Vec::with_capacity(SAMPLES - 1);
        let mut candidate_rates = Vec::with_capacity(SAMPLES - 1);
        let mut speedups = Vec::with_capacity(SAMPLES - 1);
        for sample in 0..SAMPLES {
            let (baseline, candidate) = if sample % 2 == 0 {
                (measure(false), measure(true))
            } else {
                let candidate = measure(true);
                (measure(false), candidate)
            };
            if sample > 0 {
                baseline_rates.push(baseline);
                candidate_rates.push(candidate);
                speedups.push(candidate / baseline);
            }
        }
        baseline_rates.sort_by(f64::total_cmp);
        candidate_rates.sort_by(f64::total_cmp);
        speedups.sort_by(f64::total_cmp);
        let median = speedups.len() / 2;

        println!(
            "METRIC bytestream_write_latency_metrics_baseline_per_second={:.3}",
            baseline_rates[median]
        );
        println!(
            "METRIC bytestream_write_latency_metrics_candidate_per_second={:.3}",
            candidate_rates[median]
        );
        println!(
            "METRIC bytestream_write_latency_metrics_speedup_ratio={:.6}",
            speedups[median]
        );
    }

    #[test]
    fn render_includes_recorded_metrics() {
        let metrics = Metrics::new("eu-west".into(), "acme".into());
        metrics.record_http("/up", StatusCode::OK, Duration::from_millis(10));
        metrics.record_http(
            "/api/cache/keyvalue",
            StatusCode::INTERNAL_SERVER_ERROR,
            Duration::from_millis(20),
        );
        metrics.record_artifact_read(ArtifactProducer::Xcode, "ok", 5);
        metrics.record_artifact_write(ArtifactProducer::Module, "ok", 10);
        metrics.record_artifact_egress(
            ArtifactProducer::Module,
            "ok",
            10,
            Duration::from_millis(30),
        );
        metrics.record_artifact_serving_path("mmap");
        metrics.record_segment_refresh(
            ArtifactProducer::Xcode,
            "ok",
            "action_cache",
            5,
            Duration::from_millis(4),
        );
        metrics.record_segment_eviction(ArtifactProducer::Xcode, "ok", 2);
        metrics.record_segment_shed_age(7_200.0);
        metrics.record_capacity_eviction_report_dropped();
        metrics.record_reapi_chunking_event("splice", "ok");
        metrics.record_reapi_chunking_bytes("logical", 2048);
        metrics.record_replication(
            "https://kura.example.com/internal",
            "upsert_artifact",
            "ok",
            Duration::from_millis(5),
        );
        metrics.record_replication_apply("replication", "artifact", "applied");
        metrics.record_replication_apply("replication", "namespace_delete", "ignored_older");
        metrics.update_replication_bandwidth_limits(10_485_760, 5_242_880, 100);
        metrics.record_multipart_part("ok");
        metrics.record_file_descriptor_wait("ok", Duration::from_millis(1));
        metrics.record_file_operation("open_read", "ok", Duration::from_millis(2), 42);
        metrics.update_file_descriptor_pool(64, 3, 61, 1);
        metrics.update_http_inflight(2);
        metrics.update_public_http_inflight(1);
        metrics.update_public_request_latency_ewma(Duration::from_millis(42));
        metrics.observe_public_request_latency(
            "http",
            "/api/cache/cas/{id}",
            Duration::from_millis(12),
        );
        metrics.update_grpc_inflight(1);
        metrics.update_segment_handles_cached(2);
        metrics.update_segment_handle_cache_capacity(8);
        metrics.record_segment_handle_cache_lookup("hit");
        metrics.record_segment_handle_cache_lookup("miss");
        metrics.record_segment_handle_evictions("capacity", 1);
        metrics.update_manifest_index_entries(7);
        metrics.update_manifest_cache_bytes(1024);
        metrics.update_manifest_cache_capacity_bytes(2048);
        metrics.record_manifest_cache_lookup("hit");
        metrics.record_manifest_cache_admission("admitted");
        metrics.record_manifest_cache_evictions("capacity", 1);
        metrics.record_manifest_index_rebuild("ok", Duration::from_millis(3));
        metrics.update_multipart_uploads(2, 256);
        metrics.update_data_dir_bytes("rocksdb", 4096);
        metrics.update_discovered_peer_nodes(3);
        metrics.update_analytics_queue(1000, 2);
        metrics.record_analytics_event("xcode", "sent", 2);
        metrics.record_analytics_batch("xcode", "ok", Duration::from_millis(7));
        metrics.update_analytics_circuit_state("xcode", 1);
        metrics.record_analytics_circuit_transition("xcode", "closed", "open");
        metrics.update_analytics_outbox_depth(0);
        metrics.update_segment_generation_count("old", 1);
        metrics.update_process_memory(1024, 2048);
        metrics.update_process_resident_breakdown(768, 256);
        metrics.update_container_memory(
            crate::memory::ContainerMemorySnapshot {
                current_bytes: 1_500,
                limit_bytes: Some(4_096),
                anon_bytes: Some(700),
                file_bytes: Some(600),
                kernel_bytes: Some(200),
                slab_reclaimable_bytes: Some(150),
                slab_unreclaimable_bytes: Some(50),
                inactive_file_bytes: Some(100),
                shmem_bytes: Some(50),
                sock_bytes: Some(30),
                file_dirty_bytes: Some(20),
                file_writeback_bytes: Some(10),
                max_events: Some(4),
                oom_events: Some(1),
                oom_kill_events: Some(0),
                workingset_refault_file: Some(8),
            },
            8_192,
        );
        metrics.update_transient_memory_reserved(512);
        metrics.update_jemalloc_stats(700, 900, 200);
        metrics.update_rocksdb_memory(256, 64, 4096, 512, 2048);
        metrics.update_memory_limits(4_096, 8_192);
        metrics.update_memory_protection(2_048, 1_024);
        metrics.update_memory_pressure_state(1);
        metrics.update_response_stream_pool_capacity(16 * 1024 * 1024, 10 * 1024 * 1024, 32);
        metrics.add_response_stream_reservation("http", 1024 * 1024);
        metrics.add_response_stream_waiter("bytestream");
        metrics.record_response_stream_admission("http", "immediate", Duration::from_millis(1));
        metrics.record_memory_pressure_transition("normal", "constrained");
        metrics.update_background_work_paused("segment_refresh", true);
        metrics.record_memory_action("manifest_cache_trim");
        metrics.record_memory_action_bytes("manifest_cache_trim", 512);
        metrics.update_snapshot_cache(1_024, 2_048, 1, 2, 3, 256);
        metrics.update_runtime_state(1, true, false, true, true);
        metrics.update_membership_generation(7);
        metrics.record_membership_peer_changes("lost", 1);
        metrics.record_membership_peer_changes("discovered", 2);
        metrics.record_writer_lock_acquire_failure();
        metrics.record_node_geo(&NodeLocation {
            country: Some("US".into()),
            subdivision: Some("US-VA".into()),
        });

        let rendered = metrics.render();

        assert!(rendered.contains("kura_http_requests_total"));
        assert!(rendered.contains("kura_http_exceptions_total"));
        assert!(
            rendered
                .lines()
                .filter(|line| line.starts_with("kura_http_request_duration_seconds"))
                .all(|line| !line.contains("route="))
        );
        assert!(
            rendered
                .lines()
                .filter(|line| line.starts_with("kura_http_requests_total"))
                .all(|line| !line.contains("method="))
        );
        assert!(
            rendered
                .lines()
                .filter(|line| line.starts_with("kura_replication_request_duration_seconds"))
                .all(|line| !line.contains("target="))
        );
        assert!(rendered.contains("kura_artifact_reads_total"));
        assert!(rendered.contains("kura_artifact_write_bytes_total"));
        assert!(rendered.contains("kura_artifact_write_size_bytes_bucket"));
        assert!(rendered.contains("kura_artifact_egress_completions_total"));
        assert!(rendered.contains("kura_artifact_egress_bytes_total"));
        assert!(rendered.contains("kura_artifact_egress_duration_seconds"));
        assert!(rendered.contains("kura_artifact_egress_throughput_bytes_per_second"));
        assert!(rendered.contains("kura_artifact_serving_paths_total"));
        assert!(rendered.contains("kura_public_request_latency_seconds"));
        assert!(rendered.contains("transport=\"http\""));
        assert!(rendered.contains("kura_segment_refreshes_total"));
        assert!(rendered.contains("kura_segment_evicted_artifacts_total"));
        assert!(rendered.contains("kura_segment_shed_age_seconds"));
        assert!(rendered.contains("kura_capacity_eviction_reports_dropped_total"));
        assert!(rendered.contains("kura_reapi_chunking_events_total"));
        assert!(rendered.contains("operation=\"splice\""));
        assert!(rendered.contains("kura_reapi_chunking_bytes_total"));
        assert!(rendered.contains("kura_replication_requests_total"));
        assert!(rendered.contains("kura_replication_apply_results_total"));
        assert!(rendered.contains("source=\"replication\""));
        assert!(rendered.contains("item_type=\"artifact\""));
        assert!(rendered.contains("item_type=\"namespace_delete\""));
        assert!(rendered.contains("outcome=\"applied\""));
        assert!(rendered.contains("outcome=\"ignored_older\""));
        assert!(rendered.contains("kura_multipart_parts_total"));
        assert!(rendered.contains(&format!("kura_build_info{{version=\"{VERSION}\"}} 1")));
        assert!(rendered.contains("kura_node_info"));
        assert!(rendered.contains("kura_node_geo_info"));
        assert!(rendered.contains("kura_file_descriptor_wait_seconds"));
        assert!(rendered.contains("kura_file_operations_total"));
        assert!(rendered.contains("kura_file_descriptor_in_use"));
        assert!(rendered.contains("kura_http_inflight_requests"));
        assert!(rendered.contains("kura_public_http_inflight_requests"));
        assert!(rendered.contains("kura_grpc_inflight_requests"));
        assert!(rendered.contains("kura_segment_handles_cached"));
        assert!(rendered.contains("kura_segment_handle_cache_capacity"));
        assert!(rendered.contains("kura_segment_handle_cache_lookups_total"));
        assert!(rendered.contains("kura_segment_handle_evictions_total"));
        assert!(rendered.contains("kura_manifest_index_entries"));
        assert!(rendered.contains("kura_manifest_cache_bytes"));
        assert!(rendered.contains("kura_manifest_cache_capacity_bytes"));
        assert!(rendered.contains("kura_manifest_cache_lookups_total"));
        assert!(rendered.contains("kura_manifest_cache_admissions_total"));
        assert!(rendered.contains("kura_manifest_cache_evictions_total"));
        assert!(rendered.contains("kura_manifest_index_rebuilds_total"));
        assert!(rendered.contains("kura_multipart_uploads"));
        assert!(rendered.contains("kura_multipart_upload_capacity 256"));
        assert!(rendered.contains("kura_tmp_dir_bytes"));
        assert!(rendered.contains("kura_data_dir_bytes{component=\"rocksdb\"} 4096"));
        assert!(rendered.contains("kura_discovered_peer_nodes"));
        assert!(rendered.contains("kura_replication_bandwidth_configured_limit_bytes_per_second"));
        assert!(rendered.contains("kura_replication_bandwidth_effective_limit_bytes_per_second"));
        assert!(rendered.contains("kura_replication_bandwidth_public_latency_target_ms"));
        assert!(rendered.contains("kura_public_request_latency_ewma_ms"));
        assert!(rendered.contains("kura_analytics_events_total"));
        assert!(rendered.contains("kura_analytics_batches_total"));
        assert!(rendered.contains("kura_analytics_batch_duration_seconds"));
        assert!(rendered.contains("kura_analytics_queue_depth"));
        assert!(rendered.contains("kura_analytics_queue_capacity"));
        assert!(rendered.contains("kura_analytics_circuit_state"));
        assert!(rendered.contains("kura_analytics_circuit_transitions_total"));
        assert!(rendered.contains("kura_analytics_outbox_depth_entries 0"));
        assert!(rendered.contains("kura_segment_generation_count"));
        assert!(rendered.contains("kura_process_resident_memory_bytes"));
        assert!(rendered.contains("kura_process_resident_anon_bytes"));
        assert!(rendered.contains("kura_process_resident_file_bytes"));
        assert!(rendered.contains("kura_container_memory_current_bytes"));
        assert!(rendered.contains("kura_container_memory_pressure_bytes"));
        assert!(rendered.contains("kura_container_memory_working_set_bytes"));
        assert!(rendered.contains("kura_container_memory_reclaimable_inactive_file_bytes"));
        assert!(rendered.contains("kura_container_memory_file_bytes"));
        // Values, not just names: a name-only assertion still passes if the gauge is
        // registered but never set, which is the branch worth pinning here.
        assert!(rendered.contains("kura_container_memory_slab_reclaimable_bytes 150"));
        assert!(rendered.contains("kura_container_memory_slab_unreclaimable_bytes 50"));
        assert!(rendered.contains("kura_container_memory_shmem_bytes"));
        assert!(rendered.contains("kura_container_memory_file_dirty_bytes"));
        assert!(rendered.contains("kura_container_memory_file_writeback_bytes"));
        assert!(rendered.contains("kura_container_memory_max_events"));
        assert!(rendered.contains("kura_container_memory_oom_kill_events"));
        assert!(rendered.contains("kura_container_memory_workingset_refault_file"));
        assert!(rendered.contains("kura_jemalloc_allocated_bytes"));
        assert!(rendered.contains("kura_jemalloc_resident_bytes"));
        assert!(rendered.contains("kura_jemalloc_retained_bytes"));
        assert!(rendered.contains("kura_rocksdb_block_cache_usage_bytes"));
        assert!(rendered.contains("kura_rocksdb_block_cache_pinned_usage_bytes"));
        assert!(rendered.contains("kura_rocksdb_block_cache_capacity_bytes"));
        assert!(rendered.contains("kura_rocksdb_write_buffer_usage_bytes"));
        assert!(rendered.contains("kura_rocksdb_write_buffer_capacity_bytes"));
        assert!(rendered.contains("kura_memory_pressure_state"));
        assert!(rendered.contains("kura_memory_pressure_transitions_total"));
        assert!(rendered.contains("kura_memory_transient_reserved_bytes"));
        // Whether the memory floor is kernel-enforced or a scheduling promise
        // only is otherwise unobservable, and it changes silently: a kubelet
        // that stops applying protection surfaces no error anywhere else.
        assert!(rendered.contains("kura_memory_protection_min_bytes 2048"));
        assert!(rendered.contains("kura_memory_protection_low_bytes 1024"));
        assert!(rendered.contains("kura_foreground_memory_waiters"));
        assert!(rendered.contains("kura_response_stream_pool_capacity_bytes"));
        assert!(rendered.contains("kura_response_stream_foreground_pool_capacity_bytes"));
        assert!(rendered.contains("kura_response_stream_degraded_slots"));
        assert!(rendered.contains("kura_response_stream_reserved_bytes"));
        assert!(rendered.contains("kura_response_stream_active"));
        assert!(rendered.contains("kura_response_stream_waiters"));
        assert!(rendered.contains("kura_response_stream_admissions_total"));
        assert!(rendered.contains("kura_response_stream_wait_duration_seconds"));
        assert!(rendered.contains("kura_background_work_paused"));
        assert!(rendered.contains("kura_memory_actions_total"));
        assert!(rendered.contains("kura_memory_action_bytes_total"));
        assert!(rendered.contains("kura_snapshot_cache_bytes"));
        assert!(rendered.contains("kura_snapshot_cache_served_full_bytes"));
        assert!(rendered.contains("kura_traffic_state"));
        assert!(rendered.contains("kura_ready_state"));
        assert!(rendered.contains("kura_membership_generation"));
        assert!(rendered.contains("kura_membership_peer_changes_total"));
        assert!(rendered.contains("change=\"lost\"} 1"));
        assert!(rendered.contains("change=\"discovered\"} 2"));
        assert!(rendered.contains("kura_drain_state"));
        assert!(rendered.contains("kura_initial_discovery_completed"));
        assert!(rendered.contains("kura_writer_lock_owned"));
        assert!(rendered.contains("kura_writer_lock_acquire_failures_total"));
        assert!(rendered.contains("kura_mmap_partial_page_exemptions_total"));
        assert!(rendered.contains("kura_process_start_time_seconds"));
        assert!(rendered.contains("region=\"eu-west\""));
        assert!(rendered.contains("tenant_id=\"acme\""));
        assert!(rendered.contains("country=\"US\""));
        assert!(rendered.contains("subdivision=\"US-VA\""));
    }
}
