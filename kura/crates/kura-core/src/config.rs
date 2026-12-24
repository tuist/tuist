use std::path::PathBuf;

use tokio::fs;

use crate::{
    constants::{
        BACKFILL_BODIES_BATCH_BYTES, DEFAULT_BACKFILL_BATCH_BYTES, DEFAULT_BACKFILL_MARGIN_PERCENT,
        DEFAULT_MULTIPART_JANITOR_INTERVAL_MS, DEFAULT_MULTIPART_UPLOAD_TTL_MS,
        DEFAULT_SYNC_DRAIN_MARGIN_MS, DEFAULT_SYNC_FEED_MAX_ROWS,
        DEFAULT_SYNC_FEED_STALE_PEER_SECS, DEFAULT_SYNC_LONG_POLL_SECS,
        DEFAULT_SYNC_PASS_START_BUFFER_MS, DEFAULT_SYNC_PEER_BODIES_SLOTS_PER_PEER,
        DEFAULT_SYNC_REGION_SETTLE_MS, DEFAULT_TMP_DIR_MAX_BYTES, DEFAULT_USAGE_BATCH_SIZE,
        DEFAULT_USAGE_DELIVERY_INTERVAL_MS, DEFAULT_USAGE_FLUSH_INTERVAL_MS,
        DEFAULT_USAGE_MAX_BUCKETS, DEFAULT_USAGE_OUTBOX_MAX_DEPTH, DEFAULT_USAGE_WINDOW_SECS,
        MAX_INLINE_REPLICATION_BODY_BYTES, SYNC_LONG_POLL_MAX_SECS,
        default_backfill_ready_ring_percent,
    },
    runtime::DataDirLock,
};

const KURA_PORT: &str = "KURA_PORT";
const KURA_TENANT_ID: &str = "KURA_TENANT_ID";
const KURA_REGION: &str = "KURA_REGION";
const KURA_TMP_DIR: &str = "KURA_TMP_DIR";
const KURA_DATA_DIR: &str = "KURA_DATA_DIR";
const KURA_TMP_DIR_MAX_BYTES: &str = "KURA_TMP_DIR_MAX_BYTES";
const KURA_CAS_CAPACITY_BYTES: &str = "KURA_CAS_CAPACITY_BYTES";
const KURA_NODE_URL: &str = "KURA_NODE_URL";
const KURA_PEER_GATEWAY_URL: &str = "KURA_PEER_GATEWAY_URL";
const KURA_PEERS: &str = "KURA_PEERS";
const KURA_DISCOVERY_DNS_NAME: &str = "KURA_DISCOVERY_DNS_NAME";
const KURA_GLOBAL_DISCOVERY_DNS_NAME: &str = "KURA_GLOBAL_DISCOVERY_DNS_NAME";
const KURA_INTERNAL_PORT: &str = "KURA_INTERNAL_PORT";
const KURA_INTERNAL_TLS_CA_CERT_PATH: &str = "KURA_INTERNAL_TLS_CA_CERT_PATH";
const KURA_INTERNAL_TLS_CERT_PATH: &str = "KURA_INTERNAL_TLS_CERT_PATH";
const KURA_INTERNAL_TLS_KEY_PATH: &str = "KURA_INTERNAL_TLS_KEY_PATH";
const KURA_PUBLIC_TLS_CERT_PATH: &str = "KURA_PUBLIC_TLS_CERT_PATH";
const KURA_PUBLIC_TLS_KEY_PATH: &str = "KURA_PUBLIC_TLS_KEY_PATH";
const KURA_HTTPS_PORT: &str = "KURA_HTTPS_PORT";
const KURA_GATEWAY_GRPC_PORT: &str = "KURA_GATEWAY_GRPC_PORT";
const KURA_ACCELERATED_FILE_SERVING_ENABLED: &str = "KURA_ACCELERATED_FILE_SERVING_ENABLED";
const KURA_ACCELERATED_FILE_SERVING_MODE: &str = "KURA_ACCELERATED_FILE_SERVING_MODE";
const KURA_ACCELERATED_FILE_SERVING_MAX_CONCURRENT: &str =
    "KURA_ACCELERATED_FILE_SERVING_MAX_CONCURRENT";
const KURA_ACCELERATED_FILE_SERVING_CHUNK_BYTES: &str = "KURA_ACCELERATED_FILE_SERVING_CHUNK_BYTES";
const KURA_ACTION_CACHE_EVICTION_CASCADE_ENABLED: &str =
    "KURA_ACTION_CACHE_EVICTION_CASCADE_ENABLED";
const KURA_ACTION_CACHE_ON_DEMAND_BACKFILL_ENABLED: &str =
    "KURA_ACTION_CACHE_ON_DEMAND_BACKFILL_ENABLED";
const KURA_ACTION_CACHE_KEPT_TTL_MS: &str = "KURA_ACTION_CACHE_KEPT_TTL_MS";

const DEFAULT_HTTPS_PORT: u16 = 4443;
const KURA_FILE_DESCRIPTOR_POOL_SIZE: &str = "KURA_FILE_DESCRIPTOR_POOL_SIZE";
const KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS: &str = "KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS";
const KURA_DRAIN_COMPLETION_TIMEOUT_MS: &str = "KURA_DRAIN_COMPLETION_TIMEOUT_MS";
const KURA_RELAXED_DURABILITY_SYNC_INTERVAL_MS: &str = "KURA_RELAXED_DURABILITY_SYNC_INTERVAL_MS";
const MAX_RELAXED_DURABILITY_SYNC_INTERVAL_MS: u64 = 60_000;
const KURA_SEGMENT_HANDLE_CACHE_SIZE: &str = "KURA_SEGMENT_HANDLE_CACHE_SIZE";
const KURA_REAPI_SPLICE_VERIFICATION_CONCURRENCY: &str =
    "KURA_REAPI_SPLICE_VERIFICATION_CONCURRENCY";
const KURA_MEMORY_SOFT_LIMIT_BYTES: &str = "KURA_MEMORY_SOFT_LIMIT_BYTES";
const KURA_MEMORY_HARD_LIMIT_BYTES: &str = "KURA_MEMORY_HARD_LIMIT_BYTES";
const KURA_SNAPSHOT_CACHE_MAX_BYTES: &str = "KURA_SNAPSHOT_CACHE_MAX_BYTES";
const KURA_MANIFEST_CACHE_MAX_BYTES: &str = "KURA_MANIFEST_CACHE_MAX_BYTES";
const KURA_MAX_KEYVALUE_BYTES: &str = "KURA_MAX_KEYVALUE_BYTES";
const KURA_METADATA_STORE_MAX_OPEN_FILES: &str = "KURA_METADATA_STORE_MAX_OPEN_FILES";
const KURA_METADATA_STORE_MAX_BACKGROUND_JOBS: &str = "KURA_METADATA_STORE_MAX_BACKGROUND_JOBS";
// The process's own anonymous footprint outside every tracked cache and pool:
// stacks, the allocator's retained arenas, and per-connection state. Measured at
// ~74 MiB on idle instances (a ~150 MiB working set less their cache sizes);
// rounded up so the derived admission budget errs small rather than committing
// anon the floor does not cover.
const PROCESS_ANON_BASELINE_BYTES: u64 = 96 * 1024 * 1024;

// Lower bounds for the four anon caches the floor fit may shrink. Each is the
// lower clamp its own ceiling-derived default already uses, so a fitted
// instance lands inside the size range an untiered instance could already have
// been given rather than somewhere new. The snapshot cache has no such clamp of
// its own (its default floor is one byte), so it takes the manifest cache's.
const MIN_ROCKSDB_BLOCK_CACHE_BYTES: usize = 16 * 1024 * 1024;
const MIN_ROCKSDB_WRITE_BUFFER_POOL_BYTES: usize = 16 * 1024 * 1024;
const MIN_MANIFEST_CACHE_BYTES: usize = 8 * 1024 * 1024;
const MIN_SNAPSHOT_CACHE_BYTES: usize = 8 * 1024 * 1024;

// What the fit holds back from the caches for admission itself. A quarter of
// the floor, but never less than this: one response stream reserves up to four
// encoded chunks (~2 MiB), and the REAPI materialization limit is half the
// transient pool, so a pool below this cannot serve a handful of concurrent
// readers or reach the 8 MiB response budget the REAPI paths are written
// against. It bounds the caches rather than allocating anything, so on a floor
// with room to spare it never binds.
const MIN_ANON_ADMISSION_RESERVE_BYTES: u64 = 32 * 1024 * 1024;
const KURA_MEMORY_FLOOR_BYTES: &str = "KURA_MEMORY_FLOOR_BYTES";
const KURA_METADATA_STORE_READ_CACHE_BYTES: &str = "KURA_METADATA_STORE_READ_CACHE_BYTES";
const KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES: &str =
    "KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES";
const KURA_METADATA_STORE_WRITE_BUFFER_BYTES: &str = "KURA_METADATA_STORE_WRITE_BUFFER_BYTES";
const KURA_METADATA_STORE_MAX_WRITE_BUFFERS: &str = "KURA_METADATA_STORE_MAX_WRITE_BUFFERS";
const KURA_ANALYTICS_SERVER_URL: &str = "KURA_ANALYTICS_SERVER_URL";
const KURA_ANALYTICS_SIGNING_KEY: &str = "KURA_ANALYTICS_SIGNING_KEY";
const KURA_ANALYTICS_BATCH_SIZE: &str = "KURA_ANALYTICS_BATCH_SIZE";
const KURA_ANALYTICS_BATCH_TIMEOUT_MS: &str = "KURA_ANALYTICS_BATCH_TIMEOUT_MS";
const KURA_ANALYTICS_QUEUE_CAPACITY: &str = "KURA_ANALYTICS_QUEUE_CAPACITY";
const KURA_ANALYTICS_REQUEST_TIMEOUT_MS: &str = "KURA_ANALYTICS_REQUEST_TIMEOUT_MS";
const KURA_ANALYTICS_CIRCUIT_BREAKER_FAILURE_THRESHOLD: &str =
    "KURA_ANALYTICS_CIRCUIT_BREAKER_FAILURE_THRESHOLD";
const KURA_ANALYTICS_CIRCUIT_BREAKER_OPEN_MS: &str = "KURA_ANALYTICS_CIRCUIT_BREAKER_OPEN_MS";
const KURA_ANALYTICS_OUTBOX_MAX_ENTRIES: &str = "KURA_ANALYTICS_OUTBOX_MAX_ENTRIES";
const KURA_ANALYTICS_OUTBOX_MAX_BYTES: &str = "KURA_ANALYTICS_OUTBOX_MAX_BYTES";
const KURA_ANALYTICS_OUTBOX_MAX_BATCH_BYTES: &str = "KURA_ANALYTICS_OUTBOX_MAX_BATCH_BYTES";

/// Dual-cap defaults for the durable analytics outbox. Entries is the
/// secondary bound (protects RocksDB metadata cost); bytes is the
/// primary bound (protects the data volume). The per-batch ceiling
/// bounds the encoded size of any single append, keeping one
/// unusually large batch from consuming the whole budget or looping
/// against HTTP 413.
const DEFAULT_ANALYTICS_OUTBOX_MAX_ENTRIES: usize = 200_000;
const DEFAULT_ANALYTICS_OUTBOX_MAX_BYTES: u64 = 256 * 1024 * 1024;
const DEFAULT_ANALYTICS_OUTBOX_MAX_BATCH_BYTES: usize = 512 * 1024;
const KURA_CONTROL_PLANE_URL: &str = "KURA_CONTROL_PLANE_URL";
const KURA_AUTH_TUIST_URL: &str = "KURA_AUTH_TUIST_URL";
const KURA_CONTROL_PLANE_CLIENT_ID: &str = "KURA_CONTROL_PLANE_CLIENT_ID";
const KURA_CONTROL_PLANE_CLIENT_SECRET: &str = "KURA_CONTROL_PLANE_CLIENT_SECRET";
const KURA_USAGE_WINDOW_SECS: &str = "KURA_USAGE_WINDOW_SECS";
const KURA_USAGE_FLUSH_INTERVAL_MS: &str = "KURA_USAGE_FLUSH_INTERVAL_MS";
const KURA_USAGE_DELIVERY_INTERVAL_MS: &str = "KURA_USAGE_DELIVERY_INTERVAL_MS";
const KURA_USAGE_BATCH_SIZE: &str = "KURA_USAGE_BATCH_SIZE";
const KURA_USAGE_MAX_BUCKETS: &str = "KURA_USAGE_MAX_BUCKETS";
const KURA_USAGE_OUTBOX_MAX_DEPTH: &str = "KURA_USAGE_OUTBOX_MAX_DEPTH";
const KURA_REPLICATION_BANDWIDTH_LIMIT_BYTES_PER_SECOND: &str =
    "KURA_REPLICATION_BANDWIDTH_LIMIT_BYTES_PER_SECOND";
const KURA_REPLICATION_PUBLIC_LATENCY_TARGET_MS: &str = "KURA_REPLICATION_PUBLIC_LATENCY_TARGET_MS";
const KURA_MULTIPART_UPLOAD_TTL_MS: &str = "KURA_MULTIPART_UPLOAD_TTL_MS";
const KURA_MULTIPART_JANITOR_INTERVAL_MS: &str = "KURA_MULTIPART_JANITOR_INTERVAL_MS";
const KURA_MULTIPART_MAX_ACTIVE_UPLOADS: &str = "KURA_MULTIPART_MAX_ACTIVE_UPLOADS";
const KURA_MULTIPART_MAX_STORED_BYTES: &str = "KURA_MULTIPART_MAX_STORED_BYTES";
const KURA_BACKFILL_MARGIN_PERCENT: &str = "KURA_BACKFILL_MARGIN_PERCENT";
const KURA_BACKFILL_READY_RING_PERCENT: &str = "KURA_BACKFILL_READY_RING_PERCENT";
const KURA_BACKFILL_BATCH_BYTES: &str = "KURA_BACKFILL_BATCH_BYTES";
const KURA_SYNC_FEED_MAX_ROWS: &str = "KURA_SYNC_FEED_MAX_ROWS";
const KURA_SYNC_LONG_POLL_SECS: &str = "KURA_SYNC_LONG_POLL_SECS";
const KURA_SYNC_PASS_START_BUFFER_MS: &str = "KURA_SYNC_PASS_START_BUFFER_MS";
const KURA_SYNC_REGION_SETTLE_MS: &str = "KURA_SYNC_REGION_SETTLE_MS";
const KURA_SYNC_FEED_STALE_PEER_SECS: &str = "KURA_SYNC_FEED_STALE_PEER_SECS";
const KURA_SYNC_DRAIN_MARGIN_MS: &str = "KURA_SYNC_DRAIN_MARGIN_MS";
const KURA_SYNC_PEER_BODIES_SLOTS_PER_PEER: &str = "KURA_SYNC_PEER_BODIES_SLOTS_PER_PEER";
const KURA_SYNC_PEER_SERVING_MAX_INFLIGHT: &str = "KURA_SYNC_PEER_SERVING_MAX_INFLIGHT";
const KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT: &str = "KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT";
const KURA_OTEL_SERVICE_NAME: &str = "KURA_OTEL_SERVICE_NAME";
const KURA_OTEL_DEPLOYMENT_ENVIRONMENT: &str = "KURA_OTEL_DEPLOYMENT_ENVIRONMENT";
const KURA_SENTRY_DSN: &str = "KURA_SENTRY_DSN";
const KURA_SENTRY_PULSE_DSN: &str = "KURA_SENTRY_PULSE_DSN";
const KURA_SENTRY_PULSE_CA_CERT_PEM: &str = "KURA_SENTRY_PULSE_CA_CERT_PEM";
const KURA_SENTRY_PULSE_TLS_OVERRIDE: &str = "KURA_SENTRY_PULSE_TLS_OVERRIDE";
const KURA_REQUEST_LOG_SAMPLE_RATE: &str = "KURA_REQUEST_LOG_SAMPLE_RATE";
const KURA_SLOW_REQUEST_THRESHOLD_MS: &str = "KURA_SLOW_REQUEST_THRESHOLD_MS";
const KURA_WARNING_LOG_INTERVAL_MS: &str = "KURA_WARNING_LOG_INTERVAL_MS";
const KURA_NODE_COUNTRY: &str = "KURA_NODE_COUNTRY";
const KURA_NODE_SUBDIVISION: &str = "KURA_NODE_SUBDIVISION";

const BYTES_PER_MIB: u64 = 1024 * 1024;
const MEMORY_WATERMARK_MIN_GAP_BYTES: u64 = 64 * BYTES_PER_MIB;
const DEFAULT_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS: u64 = 5_000;
const DEFAULT_DRAIN_COMPLETION_TIMEOUT_MS: u64 = 240_000;
const DEFAULT_MAX_KEYVALUE_BYTES: usize = 1024 * 1024;
const DEFAULT_REPLICATION_BANDWIDTH_LIMIT_BYTES_PER_SECOND: u64 = 512 * BYTES_PER_MIB;
const DEFAULT_REPLICATION_PUBLIC_LATENCY_TARGET_MS: u64 = 100;
const DEFAULT_REQUEST_LOG_SAMPLE_RATE: f64 = 0.0;
const DEFAULT_SLOW_REQUEST_THRESHOLD_MS: u64 = 30_000;
const DEFAULT_WARNING_LOG_INTERVAL_MS: u64 = 60_000;
const FALLBACK_HOST_FD_LIMIT: usize = 4096;
const FALLBACK_HOST_MEMORY_LIMIT_BYTES: u64 = 1024 * BYTES_PER_MIB;
const FALLBACK_HOST_CPU_COUNT: usize = 4;
#[cfg(target_os = "linux")]
const CGROUP_V1_UNLIMITED_THRESHOLD_BYTES: u64 = 1 << 53;

#[derive(Clone, Debug)]
pub struct Config {
    /// Plaintext port for the co-hosted HTTP cache API + h2c REAPI gRPC service,
    /// dispatching each request to the right subsystem by path. When `public_tls`
    /// is set the same surface is also served over TLS on `https_port`.
    pub port: u16,
    pub internal_port: u16,
    pub tenant_id: String,
    pub region: String,
    pub tmp_dir: PathBuf,
    pub data_dir: PathBuf,
    pub tmp_dir_max_bytes: u64,
    /// Operator-provided CAS segment-ring budget. When unset, the store
    /// derives the budget from the data-dir filesystem size at startup.
    pub cas_capacity_bytes: Option<u64>,
    pub node_url: String,
    pub peer_gateway_url: Option<String>,
    pub peer_topology: Option<crate::peer_topology::PeerTopology>,
    pub peers: Vec<String>,
    pub discovery_dns_name: Option<String>,
    pub global_discovery_dns_name: Option<String>,
    /// Where a managed pod may open peer connections (`KURA_PEER_DIAL_POLICY`,
    /// set by kura-controller). Unset on self-hosted nodes.
    pub peer_dial_policy: Option<crate::peer_dial::PeerDialPolicy>,
    pub peer_tls: Option<PeerTlsConfig>,
    pub public_tls: Option<PublicTlsConfig>,
    /// TLS port for the co-hosted HTTP+gRPC surface, active when `public_tls` is set.
    pub https_port: u16,
    /// Plaintext h2c port serving only the REAPI gRPC services, bound when set.
    /// A reverse proxy that pools upstream connections by address sends gRPC
    /// here so its gRPC and HTTP/1.1 connections to the pod never share a pool.
    pub gateway_grpc_port: Option<u16>,
    pub accelerated_file_serving: AcceleratedFileServingConfig,
    /// When true, evicting a CAS blob cascades: the action-cache entries that
    /// reference it are removed in the same atomic batch, so an entry never
    /// outlives its blobs. Gated additionally on the node's blob-refs backfill
    /// being complete (an incomplete reverse map must not drive deletes). The
    /// serve-side presence gates stay on regardless as the backstop.
    pub action_cache_eviction_cascade_enabled: bool,
    /// When true, an action-cache entry whose output blobs left this node is
    /// kept on a module-cache lookup and backfilled on demand in the
    /// background from another region instead of deleted, and the eviction cascade leaves entries written in another
    /// region to that read-time gate. Off restores delete-on-miss.
    pub action_cache_on_demand_backfill_enabled: bool,
    /// How long an entry the eviction cascade kept for on-demand backfill may
    /// wait for a module lookup to pull its blobs back before it is deleted,
    /// counted from when it was first kept. A pool that reads more rarely
    /// than this misses until the key changes, as before on-demand backfill.
    pub action_cache_kept_ttl_ms: u64,
    pub file_descriptor_pool_size: usize,
    pub file_descriptor_acquire_timeout_ms: u64,
    pub drain_completion_timeout_ms: u64,
    /// Opt-in relaxed durability. When set, writes are acknowledged once they
    /// reach the page cache and a background task fsyncs segments and the WAL
    /// on this interval, so a kernel crash or power loss can lose up to one
    /// interval of acknowledged writes. A process crash loses nothing. `None`
    /// keeps the default: every acknowledged write is fsynced first.
    pub relaxed_durability_sync_interval_ms: Option<u64>,
    /// `SpliceBlob` verifications that may stream chunks at once. Further
    /// splices wait for a slot instead of being refused.
    pub reapi_splice_verification_concurrency: usize,
    pub segment_handle_cache_size: usize,
    pub memory_limit_bytes: u64,
    pub memory_soft_limit_bytes: u64,
    pub memory_hard_limit_bytes: u64,
    /// The pod's `requests.memory`, published by the orchestrator. `None` when
    /// nothing publishes it (self-hosted, local runs, a controller too old to
    /// set it), which keeps the ceiling-derived sizing.
    pub memory_floor_bytes: Option<u64>,
    /// Set when the anon caches had to be shrunk to fit under
    /// `memory_floor_bytes`. `None` means they already fit, which is every
    /// instance whose floor is generous relative to its ceiling.
    pub anon_cache_fit: Option<AnonCacheFit>,
    pub snapshot_cache_max_bytes: usize,
    pub manifest_cache_max_bytes: usize,
    pub max_keyvalue_bytes: usize,
    pub rocksdb_max_open_files: i32,
    pub rocksdb_max_background_jobs: i32,
    pub rocksdb_block_cache_bytes: usize,
    pub rocksdb_write_buffer_manager_bytes: usize,
    pub rocksdb_write_buffer_size_bytes: usize,
    pub rocksdb_max_write_buffer_number: i32,
    pub replication_bandwidth_limit_bytes_per_second: u64,
    pub replication_public_latency_target_ms: u64,
    pub multipart_upload_ttl_ms: u64,
    pub multipart_janitor_interval_ms: u64,
    /// Fixed override; otherwise the memory controller sizes admission at runtime.
    pub multipart_max_active_uploads: Option<usize>,
    pub multipart_max_stored_bytes: u64,
    /// Share of the age-ordered segment ring (counted from the newest) whose
    /// boundary segment's seal-time stat becomes the backfill horizon; the
    /// margin's share of the ring's time span is the window's structural
    /// slack.
    pub backfill_margin_percent: u64,
    /// Segment-ring fullness (segment count vs the ring's desired total, as a
    /// percentage) at which a node still running its initial backfill cycle
    /// marks itself ready. Defaults to half the backfill margin
    /// ([`default_backfill_ready_ring_percent`]); an explicit env value
    /// overrides the derivation.
    pub backfill_ready_ring_percent: u64,
    /// Byte threshold a backfill pass composes one bodies batch against, and
    /// the cutoff above which a listed entry is fetched through the
    /// per-artifact endpoint instead of riding a batch. Never exceeds the
    /// shared response ceiling ([`BACKFILL_BODIES_BATCH_BYTES`]).
    pub backfill_batch_bytes: u64,
    /// Arrival-feed cap in rows (`KURA_SYNC_FEED_MAX_ROWS`).
    pub sync_feed_max_rows: u64,
    /// Forward-read long-poll wait (`KURA_SYNC_LONG_POLL_SECS`).
    pub sync_long_poll_secs: u64,
    /// Backward-pass start buffer below the region watermark
    /// (`KURA_SYNC_PASS_START_BUFFER_MS`).
    pub sync_pass_start_buffer_ms: u64,
    /// Settle window of the ascending region read
    /// (`KURA_SYNC_REGION_SETTLE_MS`).
    pub sync_region_settle_ms: u64,
    /// Feed consumer staleness (`KURA_SYNC_FEED_STALE_PEER_SECS`).
    pub sync_feed_stale_peer_secs: u64,
    /// Margin kept back from the drain timeout by the sibling wait
    /// (`KURA_SYNC_DRAIN_MARGIN_MS`).
    pub sync_drain_margin_ms: u64,
    /// Bodies requests one peer identity may hold in flight on the serving
    /// side (`KURA_SYNC_PEER_BODIES_SLOTS_PER_PEER`, design §11.1).
    pub sync_peer_bodies_slots_per_peer: u64,
    /// Bodies requests this node serves in flight across every peer identity
    /// (`KURA_SYNC_PEER_SERVING_MAX_INFLIGHT`, design §11.1). `None` derives
    /// it from the membership view: `max(8, visible peers × slots per peer)`.
    pub sync_peer_serving_max_inflight: Option<u64>,
    pub analytics: Option<AnalyticsConfig>,
    pub usage: Option<UsageConfig>,
    pub otlp_traces_endpoint: Option<String>,
    pub otel_service_name: String,
    pub otel_deployment_environment: String,
    pub sentry_dsn: Option<String>,
    /// A second DSN that receives a copy of every Sentry envelope, for
    /// comparing Pulse with the primary backend. Only used alongside
    /// `sentry_dsn`; an unparseable value is reported and ignored rather than
    /// failing startup, so this copy can never stop Kura.
    pub sentry_pulse_dsn: Option<String>,
    /// The CA, as PEM, that Pulse's TLS certificate is verified against
    /// instead of the native trust store. When set, an `http://` Pulse DSN
    /// moves to `https://` on the same port. `KURA_SENTRY_PULSE_TLS_OVERRIDE`
    /// `off` leaves it unset, so a restart sends the copy back to plaintext.
    pub sentry_pulse_ca_pem: Option<String>,
    pub request_log_sample_rate: f64,
    pub slow_request_threshold_ms: u64,
    pub warning_log_interval_ms: u64,
    /// Deployment-provided ISO 3166-1 alpha-2 country code for the node,
    /// stamped as `geo.country.iso_code` on the OTel Resource. Derived from
    /// the datacenter the node runs in; there is no runtime discovery behind
    /// it, so an unset value simply leaves the attribute off.
    pub node_country_override: Option<String>,
    /// Deployment-provided ISO 3166-2 subdivision code for the node (e.g.
    /// `US-CA`), stamped as `geo.region.iso_code` on the OTel Resource.
    pub node_subdivision_override: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PeerTlsConfig {
    pub ca_cert_path: PathBuf,
    pub cert_path: PathBuf,
    pub key_path: PathBuf,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PublicTlsConfig {
    pub cert_path: PathBuf,
    pub key_path: PathBuf,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AcceleratedFileServingConfig {
    pub enabled: bool,
    pub mode: AcceleratedFileServingMode,
    pub max_concurrent: usize,
    pub chunk_bytes: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AcceleratedFileServingMode {
    Sendfile,
    Splice,
}

impl AcceleratedFileServingMode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Sendfile => "sendfile",
            Self::Splice => "splice",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AnalyticsConfig {
    pub server_url: String,
    pub signing_key: String,
    pub batch_size: usize,
    pub batch_timeout_ms: u64,
    pub queue_capacity: usize,
    pub request_timeout_ms: u64,
    pub circuit_breaker_failure_threshold: usize,
    pub circuit_breaker_open_ms: u64,
    /// Depth cap on the durable outbox column family, in entries.
    /// Once the in-memory counter reaches this value the producer
    /// drops new batches with a `outbox_full_entries` shed counter
    /// rather than blocking the cache hot path. Secondary bound: the
    /// primary bound is [`Self::outbox_max_bytes`]. Both caps are
    /// dropped from Sentry / OpenTelemetry / Vector's dual-cap
    /// telemetry-outbox pattern.
    pub outbox_max_entries: usize,
    /// Byte cap on the durable outbox column family, read from
    /// RocksDB's `estimate-live-data-size` property. Primary bound
    /// on disk usage. The producer drops new batches with a
    /// `outbox_full_bytes` shed counter above this ceiling.
    pub outbox_max_bytes: u64,
    /// Per-batch encoded-size ceiling. Refuses batches that would
    /// exceed the server's accepted body limit before they land on
    /// disk, so one unusually large batch cannot consume the whole
    /// outbox budget or retry forever against HTTP 413.
    pub outbox_max_batch_bytes: usize,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct UsageConfig {
    pub control_plane_url: String,
    pub client_id: String,
    pub client_secret: String,
    pub window_secs: u64,
    pub flush_interval_ms: u64,
    pub delivery_interval_ms: u64,
    pub batch_size: usize,
    pub max_buckets: usize,
    pub outbox_max_depth: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct HostResources {
    pub file_descriptor_limit: usize,
    pub memory_limit_bytes: u64,
    pub cpu_count: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct DerivedRuntimeDefaults {
    file_descriptor_pool_size: usize,
    file_descriptor_acquire_timeout_ms: u64,
    drain_completion_timeout_ms: u64,
    segment_handle_cache_size: usize,
    reapi_splice_verification_concurrency: usize,
    memory_soft_limit_bytes: u64,
    memory_hard_limit_bytes: u64,
    manifest_cache_max_bytes: usize,
    max_keyvalue_bytes: usize,
    metadata_store_max_open_files: i32,
    metadata_store_max_background_jobs: i32,
    metadata_store_read_cache_bytes: usize,
    metadata_store_write_buffer_pool_bytes: usize,
    metadata_store_write_buffer_bytes: usize,
    metadata_store_max_write_buffers: i32,
}

impl HostResources {
    fn detect() -> Self {
        Self {
            file_descriptor_limit: detect_file_descriptor_limit()
                .unwrap_or(FALLBACK_HOST_FD_LIMIT)
                .max(256),
            memory_limit_bytes: detect_memory_limit_bytes()
                .unwrap_or(FALLBACK_HOST_MEMORY_LIMIT_BYTES)
                .max(1),
            cpu_count: detect_cpu_count().max(1),
        }
    }
}

impl DerivedRuntimeDefaults {
    fn from_host_resources(host_resources: HostResources) -> Self {
        let reserved_fds = host_resources.file_descriptor_limit.max(64) / 8;
        let usable_fds = host_resources
            .file_descriptor_limit
            .saturating_sub(reserved_fds.max(64))
            .max(256);
        let file_descriptor_pool_size = clamp_usize(usable_fds / 2, 128, 4096);
        let segment_handle_cache_size = clamp_usize(file_descriptor_pool_size / 8, 16, 256)
            .min(file_descriptor_pool_size.saturating_sub(1).max(1));
        let metadata_store_max_open_files =
            clamp_usize(usable_fds / 2, 128, 1024).min(i32::MAX as usize) as i32;

        let memory_limit_bytes = host_resources.memory_limit_bytes.max(1);
        let memory_soft_limit_bytes = round_down_to_mib(memory_limit_bytes * 60 / 100).max(1);
        let memory_hard_limit_bytes = round_down_to_mib(memory_limit_bytes * 85 / 100)
            .max(memory_soft_limit_bytes.saturating_add(1))
            .min(memory_limit_bytes.saturating_sub(1).max(1));
        let manifest_cache_max_bytes = clamp_bytes_to_usize(
            round_down_to_mib(memory_soft_limit_bytes / 16),
            8 * BYTES_PER_MIB,
            64 * BYTES_PER_MIB,
        );
        let metadata_store_read_cache_bytes = clamp_bytes_to_usize(
            round_down_to_mib(memory_limit_bytes / 32),
            16 * BYTES_PER_MIB,
            128 * BYTES_PER_MIB,
        );
        let metadata_store_write_buffer_pool_bytes = clamp_bytes_to_usize(
            round_down_to_mib(memory_limit_bytes / 32),
            16 * BYTES_PER_MIB,
            128 * BYTES_PER_MIB,
        );
        let metadata_store_write_buffer_bytes = clamp_bytes_to_usize(
            round_down_to_mib((metadata_store_write_buffer_pool_bytes as u64) / 4),
            4 * BYTES_PER_MIB,
            32 * BYTES_PER_MIB,
        )
        .min(metadata_store_write_buffer_pool_bytes);
        let metadata_store_max_write_buffers = clamp_usize(
            metadata_store_write_buffer_pool_bytes / metadata_store_write_buffer_bytes.max(1),
            2,
            8,
        ) as i32;

        Self {
            file_descriptor_pool_size,
            file_descriptor_acquire_timeout_ms: DEFAULT_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS,
            drain_completion_timeout_ms: DEFAULT_DRAIN_COMPLETION_TIMEOUT_MS,
            segment_handle_cache_size,
            // Each verification hashes chunks through one 256 KiB buffer, so
            // the limit is CPU- and disk-bound rather than memory-bound.
            reapi_splice_verification_concurrency: clamp_usize(host_resources.cpu_count, 4, 16),
            memory_soft_limit_bytes,
            memory_hard_limit_bytes,
            manifest_cache_max_bytes,
            max_keyvalue_bytes: DEFAULT_MAX_KEYVALUE_BYTES,
            metadata_store_max_open_files,
            metadata_store_max_background_jobs: clamp_usize(host_resources.cpu_count, 1, 8) as i32,
            metadata_store_read_cache_bytes,
            metadata_store_write_buffer_pool_bytes,
            metadata_store_write_buffer_bytes,
            metadata_store_max_write_buffers,
        }
    }
}

/// The outcome of fitting the anon caches to the pod's memory floor.
///
/// Carried on the config so `run_with_config` can report it once tracing is up:
/// the fit runs during parsing, which is before any subscriber exists.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct AnonCacheFit {
    /// What the caches would have held before fitting, caches only.
    pub requested_bytes: u64,
    /// What they hold after it.
    pub fitted_bytes: u64,
    /// The ceiling they were fitted to.
    pub allowance_bytes: u64,
}

enum AnonCacheFitOutcome {
    /// The configured caches already fit under the floor.
    Fits,
    Fitted {
        sizes: [usize; ANON_CACHE_COUNT],
        fit: AnonCacheFit,
    },
    /// Even at their minimum sizes the caches cannot fit, which means the floor
    /// is too small to run Kura at all rather than too small for these caches.
    Impossible {
        allowance_bytes: u64,
        minimum_bytes: u64,
    },
}

const ANON_CACHE_COUNT: usize = 4;

const ANON_CACHE_MINIMUMS: [usize; ANON_CACHE_COUNT] = [
    MIN_ROCKSDB_BLOCK_CACHE_BYTES,
    MIN_ROCKSDB_WRITE_BUFFER_POOL_BYTES,
    MIN_MANIFEST_CACHE_BYTES,
    MIN_SNAPSHOT_CACHE_BYTES,
];

/// How many bytes of the floor the caches may hold between them.
///
/// The floor is the only memory the pod is guaranteed (the orchestrator maps it
/// onto cgroup v2 `memory.min`), and anon above it is what the kernel can only
/// OOM-kill. Everything anonymous therefore has to fit inside it: the process
/// baseline, these caches, and the admission budget that serves requests. This
/// is what is left for the caches once the other two are set aside.
///
/// `reserve_bytes` is what admission keeps. A quarter of the floor is the
/// preferred share; a floor too small to give that up falls back to the hard
/// minimum before the fit gives up altogether, so the caches surrender their
/// last bytes before a runnable instance is refused.
fn anon_cache_allowance_bytes(floor_bytes: u64, reserve_bytes: u64) -> u64 {
    floor_bytes
        .saturating_sub(PROCESS_ANON_BASELINE_BYTES)
        .saturating_sub(reserve_bytes)
}

/// Shrinks the anon caches until they fit under the floor's allowance.
///
/// Cache sizes are derived from the memory *ceiling* (or pinned outright by the
/// orchestrator), while the admission budget is derived from the *floor*. On an
/// instance whose ceiling is several times its floor, nothing relates the two,
/// and caches sized for the ceiling can consume the whole floor — leaving
/// admission a budget of zero, which reads downstream as a node that is Ready
/// and serves nothing. Fitting them here keeps
/// [`Config::anon_admission_budget_bytes`] positive by construction, so its
/// subtraction stays exactly what it says it is.
///
/// Shrinks proportionally rather than by priority, so a cache the operator
/// deliberately enlarged keeps its share of what room there is. An entry that
/// reaches its own minimum stops shrinking and the remainder is retaken from
/// the rest, which is why this iterates instead of scaling once.
fn fit_anon_caches_to_floor(
    floor_bytes: u64,
    caches: [usize; ANON_CACHE_COUNT],
) -> AnonCacheFitOutcome {
    // A cache already configured below its own minimum is never grown to reach
    // it, so it cannot be part of what the floor is required to cover either.
    // Charging the fixed minimums instead would refuse a floor that comfortably
    // fits what the operator actually asked for.
    let minimums = effective_anon_cache_minimums(caches);
    let minimum_bytes = sum_cache_bytes(&minimums);
    // Resolve the allowance before anything is measured against it. A floor
    // that cannot spare a quarter of itself gives admission back down to its
    // hard minimum before the fit refuses, because refusing one that could have
    // run is an outage where a smaller cache would have done. The fast path
    // below has to test against that same resolved allowance: sizes produced
    // under the fallback would otherwise never settle at `Fits`, and the fit
    // would report a shrink of zero bytes on every restart.
    let allowance_bytes = {
        let preferred_reserve = (floor_bytes / 4).max(MIN_ANON_ADMISSION_RESERVE_BYTES);
        let preferred = anon_cache_allowance_bytes(floor_bytes, preferred_reserve);
        if minimum_bytes > preferred {
            anon_cache_allowance_bytes(floor_bytes, MIN_ANON_ADMISSION_RESERVE_BYTES)
        } else {
            preferred
        }
    };
    let requested_bytes = sum_cache_bytes(&caches);
    if requested_bytes <= allowance_bytes {
        return AnonCacheFitOutcome::Fits;
    }
    if minimum_bytes > allowance_bytes {
        return AnonCacheFitOutcome::Impossible {
            allowance_bytes,
            minimum_bytes,
        };
    }

    let mut sizes = caches;
    // Each pass either lands under the allowance or pins at least one entry at
    // its minimum, so it cannot run longer than there are entries.
    for _ in 0..=ANON_CACHE_COUNT {
        let total = sum_cache_bytes(&sizes);
        if total <= allowance_bytes {
            break;
        }
        let flexible_bytes: u64 = sizes
            .iter()
            .zip(minimums)
            .filter(|(size, minimum)| **size > *minimum)
            .map(|(size, _)| *size as u64)
            .fold(0, u64::saturating_add);
        if flexible_bytes == 0 {
            break;
        }
        let pinned_bytes = total.saturating_sub(flexible_bytes);
        let flexible_target = allowance_bytes.saturating_sub(pinned_bytes);
        for (size, minimum) in sizes.iter_mut().zip(minimums) {
            if *size > minimum {
                let scaled = (*size as u64).saturating_mul(flexible_target) / flexible_bytes;
                *size = (scaled as usize).max(minimum);
            }
        }
    }

    AnonCacheFitOutcome::Fitted {
        sizes,
        fit: AnonCacheFit {
            requested_bytes,
            fitted_bytes: sum_cache_bytes(&sizes),
            allowance_bytes,
        },
    }
}

/// Sums cache sizes without wrapping.
///
/// The metadata store's block cache and write-buffer pool have no upper bound
/// of their own, so an absurd override reaches this. A wrapping sum panics in
/// debug and, in release, can wrap to a small enough total that the fit reports
/// it already fits — passing the oversized cache straight through to the budget
/// this exists to protect.
fn sum_cache_bytes(sizes: &[usize]) -> u64 {
    sizes
        .iter()
        .map(|&bytes| bytes as u64)
        .fold(0, u64::saturating_add)
}

/// The minimum each cache is held at, bounded by what it was actually given.
fn effective_anon_cache_minimums(caches: [usize; ANON_CACHE_COUNT]) -> [usize; ANON_CACHE_COUNT] {
    let mut minimums = ANON_CACHE_MINIMUMS;
    for (minimum, cache) in minimums.iter_mut().zip(caches) {
        *minimum = (*minimum).min(cache);
    }
    minimums
}

impl Config {
    /// The anonymous-memory budget admission may commit, derived from the pod's
    /// memory floor.
    ///
    /// Anything above the floor is memory the pod was never guaranteed. The
    /// kernel can take reclaimable pages back under contention, but anonymous
    /// memory it can only OOM-kill, so committing anon above the floor trades a
    /// retryable `503` for a dead pod. Bounding admission by the floor keeps the
    /// floor-to-ceiling gap for page cache and mmap-served segments, which is
    /// memory the kernel *can* reclaim.
    ///
    /// Subtracts the anon this process holds outside admission: the metadata
    /// store's block cache and write-buffer pool, the manifest cache, the
    /// action-cache snapshot cache, and a baseline for the process itself
    /// (measured at ~150 MiB total on an idle instance, of which the caches are
    /// the larger part).
    ///
    /// The block cache and the write-buffer pool are counted as two separate
    /// allocations because that is now what they are. They used to overlap —
    /// the write-buffer manager charged memtable growth to the block cache — so
    /// subtracting both over-counted. Since #12556 the manager holds its own
    /// budget, which makes this arithmetic right and also means raising
    /// `KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES` genuinely narrows what
    /// admission may hand out. That is the intended trade: a smaller admission
    /// budget sheds load with a retryable `503`, where a pool too small to
    /// absorb a write burst stalls every writer inside RocksDB instead.
    ///
    /// The snapshot cache counts for the same reason the manifest cache does:
    /// it fills to its own ceiling and is never admitted through this budget,
    /// so every byte of `KURA_SNAPSHOT_CACHE_MAX_BYTES` is anon this budget
    /// must not hand out twice.
    ///
    /// The four cache sizes this subtracts from are fitted to the floor first
    /// (see [`fit_anon_caches_to_floor`]), so the remainder is positive by
    /// construction. Without that the subtraction saturates to zero on any
    /// instance whose ceiling is several times its floor, since the caches are
    /// sized from the ceiling and this is charged against the floor.
    ///
    /// `None` when nothing published a floor, which leaves the ceiling-derived
    /// sizing in place.
    pub fn anon_admission_budget_bytes(&self) -> Option<u64> {
        let untracked = (self.rocksdb_block_cache_bytes as u64)
            .saturating_add(self.rocksdb_write_buffer_manager_bytes as u64)
            .saturating_add(self.manifest_cache_max_bytes as u64)
            .saturating_add(self.snapshot_cache_max_bytes as u64)
            .saturating_add(PROCESS_ANON_BASELINE_BYTES);
        Some(self.memory_floor_bytes?.saturating_sub(untracked))
    }

    pub fn from_env() -> Result<Self, String> {
        Self::from_lookup_with_resources(|key| std::env::var(key).ok(), HostResources::detect())
    }

    pub fn from_lookup_with_resources<F>(
        mut lookup: F,
        host_resources: HostResources,
    ) -> Result<Self, String>
    where
        F: FnMut(&str) -> Option<String>,
    {
        let mut missing = Vec::new();
        let mut invalid = Vec::new();
        let derived_defaults = DerivedRuntimeDefaults::from_host_resources(host_resources);

        let port =
            required_value(&mut lookup, KURA_PORT, &mut missing).and_then(|value| {
                match value.parse::<u16>() {
                    Ok(port) => Some(port),
                    Err(_) => {
                        invalid.push(format!("{KURA_PORT} must be a valid u16"));
                        None
                    }
                }
            });
        let internal_port =
            required_value(&mut lookup, KURA_INTERNAL_PORT, &mut missing).and_then(|value| {
                value
                    .parse::<u16>()
                    .map_err(|_| format!("{KURA_INTERNAL_PORT} must be a valid u16"))
                    .map(Some)
                    .unwrap_or_else(|error| {
                        invalid.push(error);
                        None
                    })
            });
        let tenant_id = required_value(&mut lookup, KURA_TENANT_ID, &mut missing);
        let region = required_value(&mut lookup, KURA_REGION, &mut missing);
        let tmp_dir = required_value(&mut lookup, KURA_TMP_DIR, &mut missing).map(PathBuf::from);
        let data_dir = required_value(&mut lookup, KURA_DATA_DIR, &mut missing).map(PathBuf::from);
        let tmp_dir_max_bytes =
            optional_parsed_value(&mut lookup, KURA_TMP_DIR_MAX_BYTES, &mut invalid, |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_TMP_DIR_MAX_BYTES} must be a valid u64"))
            })
            .unwrap_or(DEFAULT_TMP_DIR_MAX_BYTES);
        if tmp_dir_max_bytes == 0 {
            invalid.push(format!("{KURA_TMP_DIR_MAX_BYTES} must be greater than 0"));
        }
        let cas_capacity_bytes = optional_parsed_value(
            &mut lookup,
            KURA_CAS_CAPACITY_BYTES,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_CAS_CAPACITY_BYTES} must be a valid u64"))
            },
        );
        if cas_capacity_bytes == Some(0) {
            invalid.push(format!("{KURA_CAS_CAPACITY_BYTES} must be greater than 0"));
        }
        let node_url = required_value(&mut lookup, KURA_NODE_URL, &mut missing);
        let peer_gateway_url = lookup(KURA_PEER_GATEWAY_URL)
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty());
        let peer_topology =
            optional_parsed_value(&mut lookup, "KURA_PEER_TOPOLOGY", &mut invalid, |value| {
                let topology: crate::peer_topology::PeerTopology =
                    serde_json::from_str(value).map_err(|e| format!("KURA_PEER_TOPOLOGY: {e}"))?;
                topology.validate()?;
                Ok(topology)
            });
        let peers: Vec<String> = lookup(KURA_PEERS)
            .map(|value| {
                value
                    .split(',')
                    .map(str::trim)
                    .filter(|value| !value.is_empty())
                    .map(ToOwned::to_owned)
                    .collect()
            })
            .unwrap_or_default();
        let discovery_dns_name = lookup(KURA_DISCOVERY_DNS_NAME)
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty());
        let global_discovery_dns_name = lookup(KURA_GLOBAL_DISCOVERY_DNS_NAME)
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty());
        let peer_dial_policy = optional_parsed_value(
            &mut lookup,
            "KURA_PEER_DIAL_POLICY",
            &mut invalid,
            crate::peer_dial::PeerDialMode::parse,
        )
        .map(|mode| {
            let private_url = peer_topology
                .as_ref()
                .and_then(|topology| topology.private_url.as_deref());
            // Never `peers`: on a managed pod they are the URLs the account's
            // self-hosted nodes chose at enrollment.
            crate::peer_dial::PeerDialPolicy::new(
                mode,
                node_url
                    .as_deref()
                    .into_iter()
                    .chain(peer_gateway_url.as_deref())
                    .chain(private_url)
                    .chain(discovery_dns_name.as_deref())
                    .chain(global_discovery_dns_name.as_deref()),
            )
        });
        let accelerated_file_serving_enabled = optional_parsed_value(
            &mut lookup,
            KURA_ACCELERATED_FILE_SERVING_ENABLED,
            &mut invalid,
            |value| {
                value.parse::<bool>().map_err(|_| {
                    format!("{KURA_ACCELERATED_FILE_SERVING_ENABLED} must be a valid bool")
                })
            },
        )
        .unwrap_or(true);
        let accelerated_file_serving_mode =
            lookup(KURA_ACCELERATED_FILE_SERVING_MODE).unwrap_or_else(|| "sendfile".to_owned());
        let accelerated_file_serving_mode = match accelerated_file_serving_mode.as_str() {
            "sendfile" => Some(AcceleratedFileServingMode::Sendfile),
            "splice" => Some(AcceleratedFileServingMode::Splice),
            _ => {
                invalid.push(format!(
                    "{KURA_ACCELERATED_FILE_SERVING_MODE} must be either sendfile or splice"
                ));
                None
            }
        };
        let accelerated_file_serving_max_concurrent = optional_parsed_value(
            &mut lookup,
            KURA_ACCELERATED_FILE_SERVING_MAX_CONCURRENT,
            &mut invalid,
            |value| {
                value.parse::<usize>().map_err(|_| {
                    format!("{KURA_ACCELERATED_FILE_SERVING_MAX_CONCURRENT} must be a valid usize")
                })
            },
        )
        .unwrap_or(32);
        if accelerated_file_serving_max_concurrent == 0 {
            invalid.push(format!(
                "{KURA_ACCELERATED_FILE_SERVING_MAX_CONCURRENT} must be greater than 0"
            ));
        }
        let accelerated_file_serving_chunk_bytes = optional_parsed_value(
            &mut lookup,
            KURA_ACCELERATED_FILE_SERVING_CHUNK_BYTES,
            &mut invalid,
            |value| {
                value.parse::<usize>().map_err(|_| {
                    format!("{KURA_ACCELERATED_FILE_SERVING_CHUNK_BYTES} must be a valid usize")
                })
            },
        )
        .unwrap_or(1024 * 1024);
        if accelerated_file_serving_chunk_bytes == 0 {
            invalid.push(format!(
                "{KURA_ACCELERATED_FILE_SERVING_CHUNK_BYTES} must be greater than 0"
            ));
        }
        let accelerated_file_serving =
            accelerated_file_serving_mode.map(|mode| AcceleratedFileServingConfig {
                enabled: accelerated_file_serving_enabled,
                mode,
                max_concurrent: accelerated_file_serving_max_concurrent,
                chunk_bytes: accelerated_file_serving_chunk_bytes,
            });
        let action_cache_eviction_cascade_enabled = optional_parsed_value(
            &mut lookup,
            KURA_ACTION_CACHE_EVICTION_CASCADE_ENABLED,
            &mut invalid,
            |value| {
                value.parse::<bool>().map_err(|_| {
                    format!("{KURA_ACTION_CACHE_EVICTION_CASCADE_ENABLED} must be a valid bool")
                })
            },
        )
        .unwrap_or(true);
        let action_cache_on_demand_backfill_enabled = optional_parsed_value(
            &mut lookup,
            KURA_ACTION_CACHE_ON_DEMAND_BACKFILL_ENABLED,
            &mut invalid,
            |value| {
                value.parse::<bool>().map_err(|_| {
                    format!("{KURA_ACTION_CACHE_ON_DEMAND_BACKFILL_ENABLED} must be a valid bool")
                })
            },
        )
        .unwrap_or(true);
        let action_cache_kept_ttl_ms = optional_parsed_value(
            &mut lookup,
            KURA_ACTION_CACHE_KEPT_TTL_MS,
            &mut invalid,
            |value| match value.parse::<u64>() {
                Ok(ttl) if ttl > 0 => Ok(ttl),
                _ => Err(format!(
                    "{KURA_ACTION_CACHE_KEPT_TTL_MS} must be a positive integer"
                )),
            },
        )
        .unwrap_or(crate::constants::DEFAULT_ACTION_CACHE_KEPT_TTL_MS);
        let internal_tls_ca_cert_path = lookup(KURA_INTERNAL_TLS_CA_CERT_PATH)
            .map(PathBuf::from)
            .filter(|value| !value.as_os_str().is_empty());
        let internal_tls_cert_path = lookup(KURA_INTERNAL_TLS_CERT_PATH)
            .map(PathBuf::from)
            .filter(|value| !value.as_os_str().is_empty());
        let internal_tls_key_path = lookup(KURA_INTERNAL_TLS_KEY_PATH)
            .map(PathBuf::from)
            .filter(|value| !value.as_os_str().is_empty());
        let peer_tls = match (
            internal_tls_ca_cert_path,
            internal_tls_cert_path,
            internal_tls_key_path,
        ) {
            (None, None, None) => None,
            (Some(ca_cert_path), Some(cert_path), Some(key_path)) => Some(PeerTlsConfig {
                ca_cert_path,
                cert_path,
                key_path,
            }),
            _ => {
                invalid.push(format!(
                    "{KURA_INTERNAL_TLS_CA_CERT_PATH}, {KURA_INTERNAL_TLS_CERT_PATH}, and {KURA_INTERNAL_TLS_KEY_PATH} must either all be set or all be unset"
                ));
                None
            }
        };
        let public_tls_cert_path = lookup(KURA_PUBLIC_TLS_CERT_PATH)
            .map(PathBuf::from)
            .filter(|value| !value.as_os_str().is_empty());
        let public_tls_key_path = lookup(KURA_PUBLIC_TLS_KEY_PATH)
            .map(PathBuf::from)
            .filter(|value| !value.as_os_str().is_empty());
        let public_tls = match (public_tls_cert_path, public_tls_key_path) {
            (None, None) => None,
            (Some(cert_path), Some(key_path)) => Some(PublicTlsConfig {
                cert_path,
                key_path,
            }),
            _ => {
                invalid.push(format!(
                    "{KURA_PUBLIC_TLS_CERT_PATH} and {KURA_PUBLIC_TLS_KEY_PATH} must either both be set or both be unset"
                ));
                None
            }
        };
        let https_port =
            optional_parsed_value(&mut lookup, KURA_HTTPS_PORT, &mut invalid, |value| {
                value
                    .parse::<u16>()
                    .map_err(|_| format!("{KURA_HTTPS_PORT} must be a valid u16"))
            })
            .unwrap_or(DEFAULT_HTTPS_PORT);
        let gateway_grpc_port =
            optional_parsed_value(&mut lookup, KURA_GATEWAY_GRPC_PORT, &mut invalid, |value| {
                value
                    .parse::<u16>()
                    .map_err(|_| format!("{KURA_GATEWAY_GRPC_PORT} must be a valid u16"))
            });
        let file_descriptor_pool_size = optional_parsed_value(
            &mut lookup,
            KURA_FILE_DESCRIPTOR_POOL_SIZE,
            &mut invalid,
            |value| {
                value
                    .parse::<usize>()
                    .map_err(|_| format!("{KURA_FILE_DESCRIPTOR_POOL_SIZE} must be a valid usize"))
            },
        )
        .unwrap_or(derived_defaults.file_descriptor_pool_size);
        if file_descriptor_pool_size == 0 {
            invalid.push(format!(
                "{KURA_FILE_DESCRIPTOR_POOL_SIZE} must be greater than 0"
            ));
        }
        let file_descriptor_acquire_timeout_ms = optional_parsed_value(
            &mut lookup,
            KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS,
            &mut invalid,
            |value| {
                value.parse::<u64>().map_err(|_| {
                    format!("{KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS} must be a valid u64")
                })
            },
        )
        .unwrap_or(derived_defaults.file_descriptor_acquire_timeout_ms);
        if file_descriptor_acquire_timeout_ms == 0 {
            invalid.push(format!(
                "{KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS} must be greater than 0"
            ));
        }
        let drain_completion_timeout_ms = optional_parsed_value(
            &mut lookup,
            KURA_DRAIN_COMPLETION_TIMEOUT_MS,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_DRAIN_COMPLETION_TIMEOUT_MS} must be a valid u64"))
            },
        )
        .unwrap_or(derived_defaults.drain_completion_timeout_ms);
        if drain_completion_timeout_ms == 0 {
            invalid.push(format!(
                "{KURA_DRAIN_COMPLETION_TIMEOUT_MS} must be greater than 0"
            ));
        }
        let relaxed_durability_sync_interval_ms = optional_parsed_value(
            &mut lookup,
            KURA_RELAXED_DURABILITY_SYNC_INTERVAL_MS,
            &mut invalid,
            |value| {
                value.parse::<u64>().map_err(|_| {
                    format!("{KURA_RELAXED_DURABILITY_SYNC_INTERVAL_MS} must be a valid u64")
                })
            },
        )
        .filter(|interval| *interval > 0);
        if relaxed_durability_sync_interval_ms
            .is_some_and(|interval| interval > MAX_RELAXED_DURABILITY_SYNC_INTERVAL_MS)
        {
            invalid.push(format!(
                "{KURA_RELAXED_DURABILITY_SYNC_INTERVAL_MS} must be at most {MAX_RELAXED_DURABILITY_SYNC_INTERVAL_MS}"
            ));
        }
        let segment_handle_cache_size = optional_parsed_value(
            &mut lookup,
            KURA_SEGMENT_HANDLE_CACHE_SIZE,
            &mut invalid,
            |value| {
                value
                    .parse::<usize>()
                    .map_err(|_| format!("{KURA_SEGMENT_HANDLE_CACHE_SIZE} must be a valid usize"))
            },
        )
        .unwrap_or_else(|| {
            derived_defaults
                .segment_handle_cache_size
                .min(file_descriptor_pool_size.saturating_sub(1).max(1))
        });
        if segment_handle_cache_size >= file_descriptor_pool_size {
            invalid.push(format!(
                "{KURA_SEGMENT_HANDLE_CACHE_SIZE} must be less than {KURA_FILE_DESCRIPTOR_POOL_SIZE} so transient file operations keep headroom"
            ));
        }
        let reapi_splice_verification_concurrency = optional_parsed_value(
            &mut lookup,
            KURA_REAPI_SPLICE_VERIFICATION_CONCURRENCY,
            &mut invalid,
            |value| {
                value.parse::<usize>().map_err(|_| {
                    format!("{KURA_REAPI_SPLICE_VERIFICATION_CONCURRENCY} must be a valid usize")
                })
            },
        )
        .unwrap_or(derived_defaults.reapi_splice_verification_concurrency);
        if reapi_splice_verification_concurrency == 0 {
            invalid.push(format!(
                "{KURA_REAPI_SPLICE_VERIFICATION_CONCURRENCY} must be greater than 0"
            ));
        }
        let memory_soft_limit_bytes_override = optional_parsed_value(
            &mut lookup,
            KURA_MEMORY_SOFT_LIMIT_BYTES,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_MEMORY_SOFT_LIMIT_BYTES} must be a valid u64"))
            },
        );
        let memory_soft_limit_bytes =
            memory_soft_limit_bytes_override.unwrap_or(derived_defaults.memory_soft_limit_bytes);
        if memory_soft_limit_bytes == 0 {
            invalid.push(format!(
                "{KURA_MEMORY_SOFT_LIMIT_BYTES} must be greater than 0"
            ));
        }
        let memory_floor_bytes = optional_parsed_value(
            &mut lookup,
            KURA_MEMORY_FLOOR_BYTES,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_MEMORY_FLOOR_BYTES} must be a valid u64"))
            },
        )
        .filter(|floor| *floor > 0);
        let memory_hard_limit_bytes_override = optional_parsed_value(
            &mut lookup,
            KURA_MEMORY_HARD_LIMIT_BYTES,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_MEMORY_HARD_LIMIT_BYTES} must be a valid u64"))
            },
        );
        let memory_hard_limit_bytes = memory_hard_limit_bytes_override.unwrap_or_else(|| {
            if memory_soft_limit_bytes_override.is_some() {
                derived_defaults
                    .memory_hard_limit_bytes
                    .max(memory_soft_limit_bytes.saturating_add(MEMORY_WATERMARK_MIN_GAP_BYTES))
            } else {
                derived_defaults.memory_hard_limit_bytes
            }
        });
        if memory_hard_limit_bytes <= memory_soft_limit_bytes {
            invalid.push(format!(
                "{KURA_MEMORY_HARD_LIMIT_BYTES} must be greater than {KURA_MEMORY_SOFT_LIMIT_BYTES}"
            ));
        }
        let memory_limit_bytes = host_resources.memory_limit_bytes.max(1);
        if memory_soft_limit_bytes >= memory_limit_bytes {
            invalid.push(format!(
                "{KURA_MEMORY_SOFT_LIMIT_BYTES} must be less than the detected runtime memory limit of {memory_limit_bytes} bytes"
            ));
        }
        if memory_hard_limit_bytes >= memory_limit_bytes {
            if memory_hard_limit_bytes_override.is_none()
                && memory_soft_limit_bytes_override.is_some()
            {
                invalid.push(format!(
                    "{KURA_MEMORY_SOFT_LIMIT_BYTES} must leave at least {MEMORY_WATERMARK_MIN_GAP_BYTES} bytes below the detected runtime memory limit of {memory_limit_bytes} bytes when {KURA_MEMORY_HARD_LIMIT_BYTES} is unset; lower {KURA_MEMORY_SOFT_LIMIT_BYTES} or set both watermarks explicitly"
                ));
            } else {
                invalid.push(format!(
                    "{KURA_MEMORY_HARD_LIMIT_BYTES} must be less than the detected runtime memory limit of {memory_limit_bytes} bytes"
                ));
            }
        }
        let mut snapshot_cache_max_bytes = optional_parsed_value(
            &mut lookup,
            KURA_SNAPSHOT_CACHE_MAX_BYTES,
            &mut invalid,
            |value| {
                value
                    .parse::<usize>()
                    .map_err(|_| format!("{KURA_SNAPSHOT_CACHE_MAX_BYTES} must be a valid usize"))
            },
        )
        .unwrap_or_else(|| {
            clamp_bytes_to_usize(
                round_down_to_mib(memory_soft_limit_bytes / 4),
                1,
                256 * BYTES_PER_MIB,
            )
        });
        if snapshot_cache_max_bytes == 0 {
            invalid.push(format!(
                "{KURA_SNAPSHOT_CACHE_MAX_BYTES} must be greater than 0"
            ));
        } else if snapshot_cache_max_bytes as u64 >= memory_soft_limit_bytes {
            invalid.push(format!(
                "{KURA_SNAPSHOT_CACHE_MAX_BYTES} must be less than {KURA_MEMORY_SOFT_LIMIT_BYTES} so the cache leaves runtime headroom"
            ));
        }
        let manifest_cache_default = clamp_usize(
            round_down_to_mib(memory_soft_limit_bytes / 16) as usize,
            (8 * BYTES_PER_MIB) as usize,
            (64 * BYTES_PER_MIB) as usize,
        );
        let mut manifest_cache_max_bytes = optional_parsed_value(
            &mut lookup,
            KURA_MANIFEST_CACHE_MAX_BYTES,
            &mut invalid,
            |value| {
                value
                    .parse::<usize>()
                    .map_err(|_| format!("{KURA_MANIFEST_CACHE_MAX_BYTES} must be a valid usize"))
            },
        )
        .unwrap_or(manifest_cache_default);
        if manifest_cache_max_bytes == 0 {
            invalid.push(format!(
                "{KURA_MANIFEST_CACHE_MAX_BYTES} must be greater than 0"
            ));
        } else if manifest_cache_max_bytes as u64 >= memory_soft_limit_bytes {
            invalid.push(format!(
                "{KURA_MANIFEST_CACHE_MAX_BYTES} must be less than {KURA_MEMORY_SOFT_LIMIT_BYTES} so the cache leaves heap headroom"
            ));
        }
        let max_keyvalue_bytes = optional_parsed_value(
            &mut lookup,
            KURA_MAX_KEYVALUE_BYTES,
            &mut invalid,
            |value| {
                value
                    .parse::<usize>()
                    .map_err(|_| format!("{KURA_MAX_KEYVALUE_BYTES} must be a valid usize"))
            },
        )
        .unwrap_or(derived_defaults.max_keyvalue_bytes);
        if max_keyvalue_bytes == 0 {
            invalid.push(format!("{KURA_MAX_KEYVALUE_BYTES} must be greater than 0"));
        } else if max_keyvalue_bytes as u64 > MAX_INLINE_REPLICATION_BODY_BYTES {
            // Key-value entries are stored inline and replicated inline, and the
            // inline replication receive path is bounded by
            // MAX_INLINE_REPLICATION_BODY_BYTES. A larger key-value limit would
            // let an entry be accepted locally but 413'd by every peer — the
            // poison-outbox loop this ceiling exists to prevent.
            invalid.push(format!(
                "{KURA_MAX_KEYVALUE_BYTES} must be at most {MAX_INLINE_REPLICATION_BODY_BYTES} so inline entries stay replicable"
            ));
        }
        let rocksdb_max_open_files = optional_parsed_value(
            &mut lookup,
            KURA_METADATA_STORE_MAX_OPEN_FILES,
            &mut invalid,
            |value| {
                value.parse::<i32>().map_err(|_| {
                    format!("{KURA_METADATA_STORE_MAX_OPEN_FILES} must be a valid i32")
                })
            },
        )
        .unwrap_or(derived_defaults.metadata_store_max_open_files);
        if !(rocksdb_max_open_files > 0 || rocksdb_max_open_files == -1) {
            invalid.push(format!(
                "{KURA_METADATA_STORE_MAX_OPEN_FILES} must be -1 or greater than 0"
            ));
        }
        let rocksdb_max_background_jobs = optional_parsed_value(
            &mut lookup,
            KURA_METADATA_STORE_MAX_BACKGROUND_JOBS,
            &mut invalid,
            |value| {
                value.parse::<i32>().map_err(|_| {
                    format!("{KURA_METADATA_STORE_MAX_BACKGROUND_JOBS} must be a valid i32")
                })
            },
        )
        .unwrap_or(derived_defaults.metadata_store_max_background_jobs);
        if rocksdb_max_background_jobs <= 0 {
            invalid.push(format!(
                "{KURA_METADATA_STORE_MAX_BACKGROUND_JOBS} must be greater than 0"
            ));
        }
        let mut rocksdb_block_cache_bytes = optional_parsed_value(
            &mut lookup,
            KURA_METADATA_STORE_READ_CACHE_BYTES,
            &mut invalid,
            |value| {
                value.parse::<usize>().map_err(|_| {
                    format!("{KURA_METADATA_STORE_READ_CACHE_BYTES} must be a valid usize")
                })
            },
        )
        .unwrap_or(derived_defaults.metadata_store_read_cache_bytes);
        if rocksdb_block_cache_bytes == 0 {
            invalid.push(format!(
                "{KURA_METADATA_STORE_READ_CACHE_BYTES} must be greater than 0"
            ));
        }
        let mut rocksdb_write_buffer_manager_bytes = optional_parsed_value(
            &mut lookup,
            KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES,
            &mut invalid,
            |value| {
                value.parse::<usize>().map_err(|_| {
                    format!("{KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES} must be a valid usize")
                })
            },
        )
        .unwrap_or(derived_defaults.metadata_store_write_buffer_pool_bytes);
        if rocksdb_write_buffer_manager_bytes == 0 {
            invalid.push(format!(
                "{KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES} must be greater than 0"
            ));
        }
        let mut rocksdb_write_buffer_size_bytes = optional_parsed_value(
            &mut lookup,
            KURA_METADATA_STORE_WRITE_BUFFER_BYTES,
            &mut invalid,
            |value| {
                value.parse::<usize>().map_err(|_| {
                    format!("{KURA_METADATA_STORE_WRITE_BUFFER_BYTES} must be a valid usize")
                })
            },
        )
        .unwrap_or(derived_defaults.metadata_store_write_buffer_bytes);
        if rocksdb_write_buffer_size_bytes == 0 {
            invalid.push(format!(
                "{KURA_METADATA_STORE_WRITE_BUFFER_BYTES} must be greater than 0"
            ));
        } else if rocksdb_write_buffer_size_bytes > rocksdb_write_buffer_manager_bytes {
            invalid.push(format!(
                "{KURA_METADATA_STORE_WRITE_BUFFER_BYTES} must be less than or equal to {KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES}"
            ));
        }
        let mut rocksdb_max_write_buffer_number = optional_parsed_value(
            &mut lookup,
            KURA_METADATA_STORE_MAX_WRITE_BUFFERS,
            &mut invalid,
            |value| {
                value.parse::<i32>().map_err(|_| {
                    format!("{KURA_METADATA_STORE_MAX_WRITE_BUFFERS} must be a valid i32")
                })
            },
        )
        .unwrap_or(derived_defaults.metadata_store_max_write_buffers);
        if rocksdb_max_write_buffer_number <= 0 {
            invalid.push(format!(
                "{KURA_METADATA_STORE_MAX_WRITE_BUFFERS} must be greater than 0"
            ));
        }
        let replication_bandwidth_limit_bytes_per_second = optional_parsed_value(
            &mut lookup,
            KURA_REPLICATION_BANDWIDTH_LIMIT_BYTES_PER_SECOND,
            &mut invalid,
            |value| {
                value.parse::<u64>().map_err(|_| {
                    format!(
                        "{KURA_REPLICATION_BANDWIDTH_LIMIT_BYTES_PER_SECOND} must be a valid u64"
                    )
                })
            },
        )
        .unwrap_or(DEFAULT_REPLICATION_BANDWIDTH_LIMIT_BYTES_PER_SECOND);
        let replication_public_latency_target_ms = optional_parsed_value(
            &mut lookup,
            KURA_REPLICATION_PUBLIC_LATENCY_TARGET_MS,
            &mut invalid,
            |value| {
                value.parse::<u64>().map_err(|_| {
                    format!("{KURA_REPLICATION_PUBLIC_LATENCY_TARGET_MS} must be a valid u64")
                })
            },
        )
        .unwrap_or(DEFAULT_REPLICATION_PUBLIC_LATENCY_TARGET_MS);
        let multipart_upload_ttl_ms = optional_parsed_value(
            &mut lookup,
            KURA_MULTIPART_UPLOAD_TTL_MS,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_MULTIPART_UPLOAD_TTL_MS} must be a valid u64"))
            },
        )
        .unwrap_or(DEFAULT_MULTIPART_UPLOAD_TTL_MS);
        if multipart_upload_ttl_ms == 0 {
            invalid.push(format!(
                "{KURA_MULTIPART_UPLOAD_TTL_MS} must be greater than 0"
            ));
        }
        let multipart_janitor_interval_ms = optional_parsed_value(
            &mut lookup,
            KURA_MULTIPART_JANITOR_INTERVAL_MS,
            &mut invalid,
            |value| {
                value.parse::<u64>().map_err(|_| {
                    format!("{KURA_MULTIPART_JANITOR_INTERVAL_MS} must be a valid u64")
                })
            },
        )
        .unwrap_or(DEFAULT_MULTIPART_JANITOR_INTERVAL_MS);
        if multipart_janitor_interval_ms == 0 {
            invalid.push(format!(
                "{KURA_MULTIPART_JANITOR_INTERVAL_MS} must be greater than 0"
            ));
        }
        let multipart_max_active_uploads = optional_parsed_value(
            &mut lookup,
            KURA_MULTIPART_MAX_ACTIVE_UPLOADS,
            &mut invalid,
            |value| {
                value.parse::<usize>().map_err(|_| {
                    format!("{KURA_MULTIPART_MAX_ACTIVE_UPLOADS} must be a valid usize")
                })
            },
        );
        if multipart_max_active_uploads == Some(0) {
            invalid.push(format!(
                "{KURA_MULTIPART_MAX_ACTIVE_UPLOADS} must be greater than 0"
            ));
        }
        let multipart_max_stored_bytes = optional_parsed_value(
            &mut lookup,
            KURA_MULTIPART_MAX_STORED_BYTES,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_MULTIPART_MAX_STORED_BYTES} must be a valid u64"))
            },
        )
        .unwrap_or(tmp_dir_max_bytes);
        if multipart_max_stored_bytes == 0 {
            invalid.push(format!(
                "{KURA_MULTIPART_MAX_STORED_BYTES} must be greater than 0"
            ));
        }
        let backfill_margin_percent = optional_parsed_value(
            &mut lookup,
            KURA_BACKFILL_MARGIN_PERCENT,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_BACKFILL_MARGIN_PERCENT} must be a valid u64"))
            },
        )
        .unwrap_or(DEFAULT_BACKFILL_MARGIN_PERCENT);
        if backfill_margin_percent == 0 || backfill_margin_percent > 100 {
            invalid.push(format!(
                "{KURA_BACKFILL_MARGIN_PERCENT} must be between 1 and 100"
            ));
        }
        let backfill_ready_ring_percent = optional_parsed_value(
            &mut lookup,
            KURA_BACKFILL_READY_RING_PERCENT,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_BACKFILL_READY_RING_PERCENT} must be a valid u64"))
            },
        )
        .unwrap_or_else(|| default_backfill_ready_ring_percent(backfill_margin_percent));
        if backfill_ready_ring_percent == 0 || backfill_ready_ring_percent > 100 {
            invalid.push(format!(
                "{KURA_BACKFILL_READY_RING_PERCENT} must be between 1 and 100"
            ));
        }
        let sync_feed_max_rows = parse_u64_env(
            &mut lookup,
            KURA_SYNC_FEED_MAX_ROWS,
            &mut invalid,
            DEFAULT_SYNC_FEED_MAX_ROWS,
        );
        let sync_long_poll_secs = parse_u64_env(
            &mut lookup,
            KURA_SYNC_LONG_POLL_SECS,
            &mut invalid,
            DEFAULT_SYNC_LONG_POLL_SECS,
        )
        .clamp(1, SYNC_LONG_POLL_MAX_SECS);
        let sync_pass_start_buffer_ms = parse_u64_env(
            &mut lookup,
            KURA_SYNC_PASS_START_BUFFER_MS,
            &mut invalid,
            DEFAULT_SYNC_PASS_START_BUFFER_MS,
        );
        let sync_region_settle_ms = parse_u64_env(
            &mut lookup,
            KURA_SYNC_REGION_SETTLE_MS,
            &mut invalid,
            DEFAULT_SYNC_REGION_SETTLE_MS,
        );
        let sync_feed_stale_peer_secs = parse_u64_env(
            &mut lookup,
            KURA_SYNC_FEED_STALE_PEER_SECS,
            &mut invalid,
            DEFAULT_SYNC_FEED_STALE_PEER_SECS,
        );
        let sync_drain_margin_ms = parse_u64_env(
            &mut lookup,
            KURA_SYNC_DRAIN_MARGIN_MS,
            &mut invalid,
            DEFAULT_SYNC_DRAIN_MARGIN_MS,
        );
        let sync_peer_bodies_slots_per_peer = parse_u64_env(
            &mut lookup,
            KURA_SYNC_PEER_BODIES_SLOTS_PER_PEER,
            &mut invalid,
            DEFAULT_SYNC_PEER_BODIES_SLOTS_PER_PEER,
        );
        let sync_peer_serving_max_inflight = optional_parsed_value(
            &mut lookup,
            KURA_SYNC_PEER_SERVING_MAX_INFLIGHT,
            &mut invalid,
            |value| {
                value.parse::<u64>().map_err(|_| {
                    format!("{KURA_SYNC_PEER_SERVING_MAX_INFLIGHT} must be a valid u64")
                })
            },
        );
        if sync_feed_max_rows == 0 {
            invalid.push(format!("{KURA_SYNC_FEED_MAX_ROWS} must be greater than 0"));
        }
        if sync_peer_bodies_slots_per_peer == 0 {
            invalid.push(format!(
                "{KURA_SYNC_PEER_BODIES_SLOTS_PER_PEER} must be greater than 0"
            ));
        }
        if sync_peer_serving_max_inflight == Some(0) {
            invalid.push(format!(
                "{KURA_SYNC_PEER_SERVING_MAX_INFLIGHT} must be greater than 0"
            ));
        }
        let backfill_batch_bytes = optional_parsed_value(
            &mut lookup,
            KURA_BACKFILL_BATCH_BYTES,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_BACKFILL_BATCH_BYTES} must be a valid u64"))
            },
        )
        .unwrap_or(DEFAULT_BACKFILL_BATCH_BYTES);
        if backfill_batch_bytes == 0 || backfill_batch_bytes > BACKFILL_BODIES_BATCH_BYTES {
            invalid.push(format!(
                "{KURA_BACKFILL_BATCH_BYTES} must be between 1 and {BACKFILL_BODIES_BATCH_BYTES}"
            ));
        }
        let analytics_server_url = lookup(KURA_ANALYTICS_SERVER_URL)
            .map(|value| value.trim().trim_end_matches('/').to_owned())
            .filter(|value| !value.is_empty());
        let analytics_signing_key = lookup(KURA_ANALYTICS_SIGNING_KEY)
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty());
        let analytics_batch_size = optional_parsed_value(
            &mut lookup,
            KURA_ANALYTICS_BATCH_SIZE,
            &mut invalid,
            |value| {
                value
                    .parse::<usize>()
                    .map_err(|_| format!("{KURA_ANALYTICS_BATCH_SIZE} must be a valid usize"))
            },
        )
        .unwrap_or(100);
        if analytics_batch_size == 0 {
            invalid.push(format!(
                "{KURA_ANALYTICS_BATCH_SIZE} must be greater than 0"
            ));
        }
        let analytics_batch_timeout_ms = optional_parsed_value(
            &mut lookup,
            KURA_ANALYTICS_BATCH_TIMEOUT_MS,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_ANALYTICS_BATCH_TIMEOUT_MS} must be a valid u64"))
            },
        )
        .unwrap_or(5_000);
        if analytics_batch_timeout_ms == 0 {
            invalid.push(format!(
                "{KURA_ANALYTICS_BATCH_TIMEOUT_MS} must be greater than 0"
            ));
        }
        let analytics_queue_capacity = optional_parsed_value(
            &mut lookup,
            KURA_ANALYTICS_QUEUE_CAPACITY,
            &mut invalid,
            |value| {
                value
                    .parse::<usize>()
                    .map_err(|_| format!("{KURA_ANALYTICS_QUEUE_CAPACITY} must be a valid usize"))
            },
        )
        .unwrap_or(1_000);
        if analytics_queue_capacity == 0 {
            invalid.push(format!(
                "{KURA_ANALYTICS_QUEUE_CAPACITY} must be greater than 0"
            ));
        }
        let analytics_request_timeout_ms = optional_parsed_value(
            &mut lookup,
            KURA_ANALYTICS_REQUEST_TIMEOUT_MS,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_ANALYTICS_REQUEST_TIMEOUT_MS} must be a valid u64"))
            },
        )
        .unwrap_or(5_000);
        if analytics_request_timeout_ms == 0 {
            invalid.push(format!(
                "{KURA_ANALYTICS_REQUEST_TIMEOUT_MS} must be greater than 0"
            ));
        }
        let analytics_circuit_breaker_failure_threshold = optional_parsed_value(
            &mut lookup,
            KURA_ANALYTICS_CIRCUIT_BREAKER_FAILURE_THRESHOLD,
            &mut invalid,
            |value| {
                value.parse::<usize>().map_err(|_| {
                    format!(
                        "{KURA_ANALYTICS_CIRCUIT_BREAKER_FAILURE_THRESHOLD} must be a valid usize"
                    )
                })
            },
        )
        .unwrap_or(5);
        if analytics_circuit_breaker_failure_threshold == 0 {
            invalid.push(format!(
                "{KURA_ANALYTICS_CIRCUIT_BREAKER_FAILURE_THRESHOLD} must be greater than 0"
            ));
        }
        let analytics_circuit_breaker_open_ms = optional_parsed_value(
            &mut lookup,
            KURA_ANALYTICS_CIRCUIT_BREAKER_OPEN_MS,
            &mut invalid,
            |value| {
                value.parse::<u64>().map_err(|_| {
                    format!("{KURA_ANALYTICS_CIRCUIT_BREAKER_OPEN_MS} must be a valid u64")
                })
            },
        )
        .unwrap_or(30_000);
        if analytics_circuit_breaker_open_ms == 0 {
            invalid.push(format!(
                "{KURA_ANALYTICS_CIRCUIT_BREAKER_OPEN_MS} must be greater than 0"
            ));
        }
        let analytics_outbox_max_entries = optional_parsed_value(
            &mut lookup,
            KURA_ANALYTICS_OUTBOX_MAX_ENTRIES,
            &mut invalid,
            |value| {
                value.parse::<usize>().map_err(|_| {
                    format!("{KURA_ANALYTICS_OUTBOX_MAX_ENTRIES} must be a valid usize")
                })
            },
        )
        .unwrap_or(DEFAULT_ANALYTICS_OUTBOX_MAX_ENTRIES);
        if analytics_outbox_max_entries == 0 {
            invalid.push(format!(
                "{KURA_ANALYTICS_OUTBOX_MAX_ENTRIES} must be greater than 0"
            ));
        }
        let analytics_outbox_max_bytes = optional_parsed_value(
            &mut lookup,
            KURA_ANALYTICS_OUTBOX_MAX_BYTES,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_ANALYTICS_OUTBOX_MAX_BYTES} must be a valid u64"))
            },
        )
        .unwrap_or(DEFAULT_ANALYTICS_OUTBOX_MAX_BYTES);
        if analytics_outbox_max_bytes == 0 {
            invalid.push(format!(
                "{KURA_ANALYTICS_OUTBOX_MAX_BYTES} must be greater than 0"
            ));
        }
        let analytics_outbox_max_batch_bytes = optional_parsed_value(
            &mut lookup,
            KURA_ANALYTICS_OUTBOX_MAX_BATCH_BYTES,
            &mut invalid,
            |value| {
                value.parse::<usize>().map_err(|_| {
                    format!("{KURA_ANALYTICS_OUTBOX_MAX_BATCH_BYTES} must be a valid usize")
                })
            },
        )
        .unwrap_or(DEFAULT_ANALYTICS_OUTBOX_MAX_BATCH_BYTES);
        if analytics_outbox_max_batch_bytes == 0 {
            invalid.push(format!(
                "{KURA_ANALYTICS_OUTBOX_MAX_BATCH_BYTES} must be greater than 0"
            ));
        }
        // A per-batch ceiling larger than the total byte cap would let
        // a single append overshoot the disk budget: the byte-cap check
        // runs before the append and can pass on an empty outbox, then
        // land a batch that alone exceeds the cap. Codex flagged the
        // scenario `MAX_BYTES=100_000` + `MAX_BATCH_BYTES=1_048_576`
        // producing a ~10× overshoot. Fail fast at config time rather
        // than silently accept, per `feedback_fail_fast_on_invalid_config`.
        if (analytics_outbox_max_batch_bytes as u64) > analytics_outbox_max_bytes {
            invalid.push(format!(
                "{KURA_ANALYTICS_OUTBOX_MAX_BATCH_BYTES} ({analytics_outbox_max_batch_bytes}) must be less than or equal to {KURA_ANALYTICS_OUTBOX_MAX_BYTES} ({analytics_outbox_max_bytes})"
            ));
        }
        let analytics = match (analytics_server_url, analytics_signing_key) {
            (None, None) => None,
            (Some(server_url), Some(signing_key)) => match reqwest::Url::parse(&server_url) {
                Ok(_) => Some(AnalyticsConfig {
                    server_url,
                    signing_key,
                    batch_size: analytics_batch_size,
                    batch_timeout_ms: analytics_batch_timeout_ms,
                    queue_capacity: analytics_queue_capacity,
                    request_timeout_ms: analytics_request_timeout_ms,
                    circuit_breaker_failure_threshold: analytics_circuit_breaker_failure_threshold,
                    circuit_breaker_open_ms: analytics_circuit_breaker_open_ms,
                    // Dual-cap admission bounds. Bytes is the primary
                    // bound (protects the data volume), entries is the
                    // secondary bound (protects RocksDB metadata cost),
                    // and the per-batch ceiling keeps one unusually
                    // large batch from consuming the whole budget or
                    // looping against HTTP 413.
                    outbox_max_entries: analytics_outbox_max_entries,
                    outbox_max_bytes: analytics_outbox_max_bytes,
                    outbox_max_batch_bytes: analytics_outbox_max_batch_bytes,
                }),
                Err(error) => {
                    invalid.push(format!(
                        "{KURA_ANALYTICS_SERVER_URL} must be a valid URL: {error}"
                    ));
                    None
                }
            },
            _ => {
                invalid.push(format!(
                    "{KURA_ANALYTICS_SERVER_URL} and {KURA_ANALYTICS_SIGNING_KEY} must either both be set or both be unset"
                ));
                None
            }
        };
        let usage_window_secs =
            optional_parsed_value(&mut lookup, KURA_USAGE_WINDOW_SECS, &mut invalid, |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_USAGE_WINDOW_SECS} must be a valid u64"))
            })
            .unwrap_or(DEFAULT_USAGE_WINDOW_SECS);
        if usage_window_secs == 0 {
            invalid.push(format!("{KURA_USAGE_WINDOW_SECS} must be greater than 0"));
        }
        let usage_flush_interval_ms = optional_parsed_value(
            &mut lookup,
            KURA_USAGE_FLUSH_INTERVAL_MS,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_USAGE_FLUSH_INTERVAL_MS} must be a valid u64"))
            },
        )
        .unwrap_or(DEFAULT_USAGE_FLUSH_INTERVAL_MS);
        if usage_flush_interval_ms == 0 {
            invalid.push(format!(
                "{KURA_USAGE_FLUSH_INTERVAL_MS} must be greater than 0"
            ));
        }
        let usage_delivery_interval_ms = optional_parsed_value(
            &mut lookup,
            KURA_USAGE_DELIVERY_INTERVAL_MS,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_USAGE_DELIVERY_INTERVAL_MS} must be a valid u64"))
            },
        )
        .unwrap_or(DEFAULT_USAGE_DELIVERY_INTERVAL_MS);
        if usage_delivery_interval_ms == 0 {
            invalid.push(format!(
                "{KURA_USAGE_DELIVERY_INTERVAL_MS} must be greater than 0"
            ));
        }
        let usage_batch_size =
            optional_parsed_value(&mut lookup, KURA_USAGE_BATCH_SIZE, &mut invalid, |value| {
                value
                    .parse::<usize>()
                    .map_err(|_| format!("{KURA_USAGE_BATCH_SIZE} must be a valid usize"))
            })
            .unwrap_or(DEFAULT_USAGE_BATCH_SIZE);
        if usage_batch_size == 0 {
            invalid.push(format!("{KURA_USAGE_BATCH_SIZE} must be greater than 0"));
        }
        let usage_max_buckets =
            optional_parsed_value(&mut lookup, KURA_USAGE_MAX_BUCKETS, &mut invalid, |value| {
                value
                    .parse::<usize>()
                    .map_err(|_| format!("{KURA_USAGE_MAX_BUCKETS} must be a valid usize"))
            })
            .unwrap_or(DEFAULT_USAGE_MAX_BUCKETS);
        if usage_max_buckets == 0 {
            invalid.push(format!("{KURA_USAGE_MAX_BUCKETS} must be greater than 0"));
        }
        let usage_outbox_max_depth = optional_parsed_value(
            &mut lookup,
            KURA_USAGE_OUTBOX_MAX_DEPTH,
            &mut invalid,
            |value| {
                value
                    .parse::<usize>()
                    .map_err(|_| format!("{KURA_USAGE_OUTBOX_MAX_DEPTH} must be a valid usize"))
            },
        )
        .unwrap_or(DEFAULT_USAGE_OUTBOX_MAX_DEPTH);
        if usage_outbox_max_depth == 0 {
            invalid.push(format!(
                "{KURA_USAGE_OUTBOX_MAX_DEPTH} must be greater than 0"
            ));
        }
        let control_plane_client_id = lookup(KURA_CONTROL_PLANE_CLIENT_ID)
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty());
        let control_plane_client_secret = lookup(KURA_CONTROL_PLANE_CLIENT_SECRET)
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty());
        // Usage reporting and authorization address the same server, so a node
        // given credentials and only the authorization URL has still said where
        // to report. On its own that URL says where to authorize and nothing
        // more: reading it as a usage URL would half-configure the tuple below
        // and stop a node that only authorizes from booting at all.
        let has_credentials =
            control_plane_client_id.is_some() && control_plane_client_secret.is_some();
        let control_plane_url = lookup(KURA_CONTROL_PLANE_URL)
            .or_else(|| {
                has_credentials
                    .then(|| lookup(KURA_AUTH_TUIST_URL))
                    .flatten()
            })
            .map(|value| value.trim().trim_end_matches('/').to_owned())
            .filter(|value| !value.is_empty());
        let usage = match (
            control_plane_url,
            control_plane_client_id,
            control_plane_client_secret,
        ) {
            (None, None, None) => None,
            (Some(control_plane_url), Some(client_id), Some(client_secret)) => {
                match reqwest::Url::parse(&control_plane_url) {
                    Ok(_) => Some(UsageConfig {
                        control_plane_url,
                        client_id,
                        client_secret,
                        window_secs: usage_window_secs,
                        flush_interval_ms: usage_flush_interval_ms,
                        delivery_interval_ms: usage_delivery_interval_ms,
                        batch_size: usage_batch_size,
                        max_buckets: usage_max_buckets,
                        outbox_max_depth: usage_outbox_max_depth,
                    }),
                    Err(error) => {
                        invalid.push(format!(
                            "{KURA_CONTROL_PLANE_URL} must be a valid URL: {error}"
                        ));
                        None
                    }
                }
            }
            _ => {
                invalid.push(format!(
                    "{KURA_CONTROL_PLANE_URL}, {KURA_CONTROL_PLANE_CLIENT_ID}, and {KURA_CONTROL_PLANE_CLIENT_SECRET} must either all be set or all be unset"
                ));
                None
            }
        };
        let node_country_override = lookup(KURA_NODE_COUNTRY)
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty());
        let node_subdivision_override = lookup(KURA_NODE_SUBDIVISION)
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty());
        let otlp_traces_endpoint = lookup(KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT)
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty());
        let otel_service_name = required_value(&mut lookup, KURA_OTEL_SERVICE_NAME, &mut missing);
        let otel_deployment_environment =
            required_value(&mut lookup, KURA_OTEL_DEPLOYMENT_ENVIRONMENT, &mut missing);
        let sentry_dsn = lookup(KURA_SENTRY_DSN)
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty());
        if let Some(dsn) = sentry_dsn.as_deref()
            && let Err(error) = dsn.parse::<sentry::types::Dsn>()
        {
            invalid.push(format!(
                "{KURA_SENTRY_DSN} must be a valid Sentry DSN: {error}"
            ));
        }
        let sentry_pulse_dsn = lookup(KURA_SENTRY_PULSE_DSN)
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty());
        let sentry_pulse_tls_off =
            lookup(KURA_SENTRY_PULSE_TLS_OVERRIDE).is_some_and(|value| value.trim() == "off");
        let sentry_pulse_ca_pem = lookup(KURA_SENTRY_PULSE_CA_CERT_PEM)
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty() && !sentry_pulse_tls_off);
        let sentry_pulse_dsn = match (sentry_pulse_dsn, &sentry_pulse_ca_pem) {
            (Some(dsn), Some(_)) => Some(match dsn.strip_prefix("http://") {
                Some(rest) => format!("https://{rest}"),
                None => dsn,
            }),
            (dsn, _) => dsn,
        };
        let request_log_sample_rate = optional_parsed_value(
            &mut lookup,
            KURA_REQUEST_LOG_SAMPLE_RATE,
            &mut invalid,
            |value| {
                let rate = value.parse::<f64>().map_err(|_| {
                    format!("{KURA_REQUEST_LOG_SAMPLE_RATE} must be a number between 0 and 1")
                })?;
                if rate.is_finite() && (0.0..=1.0).contains(&rate) {
                    Ok(rate)
                } else {
                    Err(format!(
                        "{KURA_REQUEST_LOG_SAMPLE_RATE} must be a number between 0 and 1"
                    ))
                }
            },
        )
        .unwrap_or(DEFAULT_REQUEST_LOG_SAMPLE_RATE);
        let slow_request_threshold_ms = optional_parsed_value(
            &mut lookup,
            KURA_SLOW_REQUEST_THRESHOLD_MS,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_SLOW_REQUEST_THRESHOLD_MS} must be a valid u64"))
            },
        )
        .unwrap_or(DEFAULT_SLOW_REQUEST_THRESHOLD_MS);
        let warning_log_interval_ms = optional_parsed_value(
            &mut lookup,
            KURA_WARNING_LOG_INTERVAL_MS,
            &mut invalid,
            |value| {
                value
                    .parse::<u64>()
                    .map_err(|_| format!("{KURA_WARNING_LOG_INTERVAL_MS} must be a valid u64"))
            },
        )
        .unwrap_or(DEFAULT_WARNING_LOG_INTERVAL_MS);

        if let (Some(port), Some(internal_port)) = (port, internal_port) {
            if internal_port == port {
                invalid.push(format!("{KURA_INTERNAL_PORT} must differ from {KURA_PORT}"));
            }
            // https_port carries the co-hosted surface over TLS, so it must not
            // collide with the plaintext port or the internal port.
            if public_tls.is_some() {
                if https_port == port {
                    invalid.push(format!("{KURA_HTTPS_PORT} must differ from {KURA_PORT}"));
                }
                if https_port == internal_port {
                    invalid.push(format!(
                        "{KURA_HTTPS_PORT} must differ from {KURA_INTERNAL_PORT}"
                    ));
                }
            }
            if let Some(gateway_grpc_port) = gateway_grpc_port {
                if gateway_grpc_port == port {
                    invalid.push(format!(
                        "{KURA_GATEWAY_GRPC_PORT} must differ from {KURA_PORT}"
                    ));
                }
                if gateway_grpc_port == internal_port {
                    invalid.push(format!(
                        "{KURA_GATEWAY_GRPC_PORT} must differ from {KURA_INTERNAL_PORT}"
                    ));
                }
                if public_tls.is_some() && gateway_grpc_port == https_port {
                    invalid.push(format!(
                        "{KURA_GATEWAY_GRPC_PORT} must differ from {KURA_HTTPS_PORT}"
                    ));
                }
            }
        }

        if let (Some(node_url), Some(internal_port)) = (node_url.as_ref(), internal_port) {
            let expected_scheme = if peer_tls.is_some() { "https" } else { "http" };
            let scheme_error = if peer_tls.is_some() {
                format!("{KURA_NODE_URL} must use https when peer mTLS is enabled")
            } else {
                format!("{KURA_NODE_URL} must use http when peer mTLS is disabled")
            };
            match reqwest::Url::parse(node_url) {
                Ok(url) => {
                    let scheme = url.scheme();
                    let port = url.port_or_known_default();
                    if scheme != expected_scheme {
                        invalid.push(scheme_error.clone());
                    }
                    if port != Some(internal_port) {
                        invalid.push(format!("{KURA_NODE_URL} must target port {internal_port}"));
                    }
                }
                Err(error) => invalid.push(format!("{KURA_NODE_URL} must be a valid URL: {error}")),
            }

            for peer in peers.iter().map(String::as_str) {
                match reqwest::Url::parse(peer) {
                    Ok(url) => {
                        if url.scheme() != expected_scheme {
                            invalid.push(format!("peer URL {peer} must use {expected_scheme}"));
                        }
                        if url.port_or_known_default() != Some(internal_port) {
                            invalid
                                .push(format!("peer URL {peer} must target port {internal_port}"));
                        }
                    }
                    Err(error) => invalid.push(format!("peer URL {peer} must be valid: {error}")),
                }
            }
        }

        if let (Some(peer_gateway_url), Some(internal_port)) =
            (peer_gateway_url.as_ref(), internal_port)
        {
            let expected_scheme = if peer_tls.is_some() { "https" } else { "http" };
            match reqwest::Url::parse(peer_gateway_url) {
                Ok(url) => {
                    if url.scheme() != expected_scheme {
                        invalid.push(format!(
                            "{KURA_PEER_GATEWAY_URL} must use {expected_scheme}"
                        ));
                    }
                    if url.port_or_known_default() != Some(internal_port) {
                        invalid.push(format!(
                            "{KURA_PEER_GATEWAY_URL} must target port {internal_port}"
                        ));
                    }
                }
                Err(error) => invalid.push(format!(
                    "{KURA_PEER_GATEWAY_URL} must be a valid URL: {error}"
                )),
            }
        }

        if peer_topology.is_some() && peer_tls.is_none() {
            invalid.push("KURA_PEER_TOPOLOGY requires peer mTLS".into());
        }

        // Fit the anon caches to the floor before the config is sealed. This runs
        // last because it has to see the final values, operator overrides
        // included: the orchestrator pins all four on managed instances, and
        // those pinned sizes are exactly the ones that can overrun a small
        // floor. Shrinking the write-buffer pool cascades into the per-buffer
        // size and the buffer count, which the pool bounds.
        let mut anon_cache_fit = None;
        if let Some(floor_bytes) = memory_floor_bytes {
            match fit_anon_caches_to_floor(
                floor_bytes,
                [
                    rocksdb_block_cache_bytes,
                    rocksdb_write_buffer_manager_bytes,
                    manifest_cache_max_bytes,
                    snapshot_cache_max_bytes,
                ],
            ) {
                AnonCacheFitOutcome::Fits => {}
                AnonCacheFitOutcome::Fitted { sizes, fit } => {
                    [
                        rocksdb_block_cache_bytes,
                        rocksdb_write_buffer_manager_bytes,
                        manifest_cache_max_bytes,
                        snapshot_cache_max_bytes,
                    ] = sizes;
                    rocksdb_write_buffer_size_bytes =
                        rocksdb_write_buffer_size_bytes.min(rocksdb_write_buffer_manager_bytes);
                    rocksdb_max_write_buffer_number = rocksdb_max_write_buffer_number.min(
                        clamp_usize(
                            rocksdb_write_buffer_manager_bytes
                                / rocksdb_write_buffer_size_bytes.max(1),
                            2,
                            8,
                        ) as i32,
                    );
                    anon_cache_fit = Some(fit);
                }
                AnonCacheFitOutcome::Impossible {
                    allowance_bytes,
                    minimum_bytes,
                } => invalid.push(format!(
                    "{KURA_MEMORY_FLOOR_BYTES} of {floor_bytes} bytes leaves {allowance_bytes} bytes for the metadata-store, manifest and snapshot caches, which need at least {minimum_bytes} bytes between them; raise the floor"
                )),
            }
        }

        if !missing.is_empty() || !invalid.is_empty() {
            let mut errors = Vec::new();
            if !missing.is_empty() {
                errors.push(format!(
                    "missing required environment variables: {}",
                    missing.join(", ")
                ));
            }
            errors.extend(invalid);
            return Err(errors.join("; "));
        }

        Ok(Self {
            port: port.expect("port should be present when configuration is valid"),
            internal_port: internal_port
                .expect("internal_port should be present when configuration is valid"),
            tenant_id: tenant_id.expect("tenant_id should be present when configuration is valid"),
            region: region.expect("region should be present when configuration is valid"),
            tmp_dir: tmp_dir.expect("tmp_dir should be present when configuration is valid"),
            data_dir: data_dir.expect("data_dir should be present when configuration is valid"),
            tmp_dir_max_bytes,
            cas_capacity_bytes,
            node_url: node_url.expect("node_url should be present when configuration is valid"),
            peer_gateway_url,
            peer_topology,
            peer_dial_policy,
            peers,
            discovery_dns_name,
            global_discovery_dns_name,
            peer_tls,
            public_tls,
            https_port,
            gateway_grpc_port,
            accelerated_file_serving: accelerated_file_serving
                .expect("accelerated_file_serving should be present when configuration is valid"),
            action_cache_eviction_cascade_enabled,
            action_cache_on_demand_backfill_enabled,
            action_cache_kept_ttl_ms,
            file_descriptor_pool_size,
            file_descriptor_acquire_timeout_ms,
            drain_completion_timeout_ms,
            relaxed_durability_sync_interval_ms,
            reapi_splice_verification_concurrency,
            segment_handle_cache_size,
            memory_limit_bytes,
            memory_soft_limit_bytes,
            memory_hard_limit_bytes,
            memory_floor_bytes,
            anon_cache_fit,
            snapshot_cache_max_bytes,
            manifest_cache_max_bytes,
            max_keyvalue_bytes,
            rocksdb_max_open_files,
            rocksdb_max_background_jobs,
            rocksdb_block_cache_bytes,
            rocksdb_write_buffer_manager_bytes,
            rocksdb_write_buffer_size_bytes,
            rocksdb_max_write_buffer_number,
            replication_bandwidth_limit_bytes_per_second,
            replication_public_latency_target_ms,
            multipart_upload_ttl_ms,
            multipart_janitor_interval_ms,
            multipart_max_active_uploads,
            multipart_max_stored_bytes,
            backfill_margin_percent,
            backfill_ready_ring_percent,
            backfill_batch_bytes,
            sync_feed_max_rows,
            sync_long_poll_secs,
            sync_pass_start_buffer_ms,
            sync_region_settle_ms,
            sync_feed_stale_peer_secs,
            sync_drain_margin_ms,
            sync_peer_bodies_slots_per_peer,
            sync_peer_serving_max_inflight,
            analytics,
            usage,
            otlp_traces_endpoint,
            otel_service_name: otel_service_name
                .expect("otel_service_name should be present when configuration is valid"),
            otel_deployment_environment: otel_deployment_environment.expect(
                "otel_deployment_environment should be present when configuration is valid",
            ),
            sentry_dsn,
            sentry_pulse_dsn,
            sentry_pulse_ca_pem,
            request_log_sample_rate,
            slow_request_threshold_ms,
            warning_log_interval_ms,
            node_country_override,
            node_subdivision_override,
        })
    }

    pub async fn ensure_data_dir_for_lock(&self) -> Result<(), std::io::Error> {
        fs::create_dir_all(&self.data_dir).await
    }

    pub async fn ensure_directories(
        &self,
        _data_dir_lock: &DataDirLock,
    ) -> Result<(), std::io::Error> {
        // Reclaim transient staging from a previous run before opening the store.
        // Everything under tmp_dir (in-flight uploads, multipart parts, peer
        // catch-up staging) is dead once the process restarts, and a failed
        // transfer can leave a partial file behind. Left to accumulate they fill
        // the data disk and RocksDB then fails to open with "No space left on
        // device", wedging the pod in a crash loop. Clearing them here — before
        // Store::open — lets such a pod free space and recover on the next start
        // instead of staying stuck out-of-space. `bootstrap` is the retired
        // legacy walker's staging directory: still swept (an upgrading node can
        // carry its leftovers in) but no longer recreated.
        for staging in ["uploads", "parts", "bootstrap", "backfill"] {
            let path = self.tmp_dir.join(staging);
            match fs::remove_dir_all(&path).await {
                Ok(()) => {}
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                Err(error) => return Err(error),
            }
        }
        fs::create_dir_all(self.tmp_dir.join("uploads")).await?;
        fs::create_dir_all(self.tmp_dir.join("parts")).await?;
        fs::create_dir_all(self.tmp_dir.join("backfill")).await?;
        fs::create_dir_all(self.data_dir.join("rocksdb")).await?;
        fs::create_dir_all(self.data_dir.join("blobs")).await?;
        fs::create_dir_all(self.data_dir.join("segments")).await?;
        fs::create_dir_all(self.data_dir.join("multipart")).await?;
        Ok(())
    }
}

fn required_value<F>(
    lookup: &mut F,
    key: &'static str,
    missing: &mut Vec<&'static str>,
) -> Option<String>
where
    F: FnMut(&str) -> Option<String>,
{
    match lookup(key) {
        Some(value) => Some(value),
        None => {
            missing.push(key);
            None
        }
    }
}

/// A plain `u64` knob with a default; a malformed value is reported like any
/// other invalid setting.
fn parse_u64_env<F>(
    lookup: &mut F,
    key: &'static str,
    invalid: &mut Vec<String>,
    default: u64,
) -> u64
where
    F: FnMut(&str) -> Option<String>,
{
    optional_parsed_value(lookup, key, invalid, |value| {
        value
            .parse::<u64>()
            .map_err(|_| format!("{key} must be a valid u64"))
    })
    .unwrap_or(default)
}

fn optional_parsed_value<T, F, P>(
    lookup: &mut F,
    key: &'static str,
    invalid: &mut Vec<String>,
    parse: P,
) -> Option<T>
where
    F: FnMut(&str) -> Option<String>,
    P: FnOnce(&str) -> Result<T, String>,
{
    let value = lookup(key)?;
    match parse(&value) {
        Ok(parsed) => Some(parsed),
        Err(error) => {
            invalid.push(error);
            None
        }
    }
}

fn clamp_usize(value: usize, min: usize, max: usize) -> usize {
    value.clamp(min, max)
}

fn clamp_bytes_to_usize(value: u64, min: u64, max: u64) -> usize {
    value.clamp(min, max).min(usize::MAX as u64) as usize
}

fn round_down_to_mib(value: u64) -> u64 {
    (value / BYTES_PER_MIB) * BYTES_PER_MIB
}

fn detect_cpu_count() -> usize {
    std::thread::available_parallelism()
        .map(|count| count.get())
        .unwrap_or(FALLBACK_HOST_CPU_COUNT)
}

fn detect_memory_limit_bytes() -> Option<u64> {
    let physical = detect_physical_memory_bytes();
    let cgroup = detect_cgroup_memory_limit_bytes();

    match (cgroup, physical) {
        (Some(cgroup_limit), Some(physical_limit)) if cgroup_limit > 0 => {
            Some(cgroup_limit.min(physical_limit))
        }
        (Some(cgroup_limit), None) if cgroup_limit > 0 => Some(cgroup_limit),
        (_, Some(physical_limit)) if physical_limit > 0 => Some(physical_limit),
        _ => None,
    }
}

fn detect_cgroup_memory_limit_bytes() -> Option<u64> {
    #[cfg(target_os = "linux")]
    {
        for (path, unlimited_threshold_bytes) in [
            ("/sys/fs/cgroup/memory.max", None),
            (
                "/sys/fs/cgroup/memory/memory.limit_in_bytes",
                Some(CGROUP_V1_UNLIMITED_THRESHOLD_BYTES),
            ),
        ] {
            let Ok(raw) = std::fs::read_to_string(path) else {
                continue;
            };
            let trimmed = raw.trim();
            if trimmed.is_empty() || trimmed == "max" {
                continue;
            }
            if let Ok(value) = trimmed.parse::<u64>()
                && value > 0
                && unlimited_threshold_bytes.is_none_or(|threshold| value < threshold)
            {
                return Some(value);
            }
        }
        None
    }
    #[cfg(not(target_os = "linux"))]
    {
        None
    }
}

fn detect_physical_memory_bytes() -> Option<u64> {
    #[cfg(unix)]
    {
        let pages = unsafe { libc::sysconf(libc::_SC_PHYS_PAGES) };
        let page_size = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
        if pages <= 0 || page_size <= 0 {
            None
        } else {
            Some((pages as u64).saturating_mul(page_size as u64))
        }
    }
    #[cfg(not(unix))]
    {
        None
    }
}

fn detect_file_descriptor_limit() -> Option<usize> {
    #[cfg(unix)]
    {
        let mut limit = libc::rlimit {
            rlim_cur: 0,
            rlim_max: 0,
        };
        let result = unsafe { libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit) };
        if result != 0 {
            return None;
        }
        if limit.rlim_cur == libc::RLIM_INFINITY {
            return Some(FALLBACK_HOST_FD_LIMIT);
        }
        Some((limit.rlim_cur as usize).max(256))
    }
    #[cfg(not(unix))]
    {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;
    use tempfile::tempdir;

    const TEST_HOST_RESOURCES: HostResources = HostResources {
        file_descriptor_limit: 4096,
        memory_limit_bytes: 1024 * 1024 * 1024,
        cpu_count: 6,
    };

    fn base_values() -> BTreeMap<String, String> {
        [
            (KURA_PORT, "4500"),
            (KURA_INTERNAL_PORT, "7443"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ]
        .into_iter()
        .map(|(key, value)| (key.to_owned(), value.to_owned()))
        .collect()
    }

    fn config_from(values: &[(&str, &str)]) -> Result<Config, String> {
        let mut merged = base_values();
        for (key, value) in values.iter() {
            merged.insert((*key).to_owned(), (*value).to_owned());
        }
        Config::from_lookup_with_resources(|key| merged.get(key).cloned(), TEST_HOST_RESOURCES)
    }

    /// A managed instance of the given memory profile: the floor and ceiling
    /// the Kubernetes controller renders, plus the four cache sizes it pins on
    /// every managed pod regardless of profile.
    fn managed_profile_config(floor_mib: u64, ceiling_mib: u64) -> Result<Config, String> {
        let mut merged = base_values();
        for (key, value) in [
            (
                KURA_MEMORY_FLOOR_BYTES,
                (floor_mib * BYTES_PER_MIB).to_string(),
            ),
            (KURA_SNAPSHOT_CACHE_MAX_BYTES, "67108864".to_owned()),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "33554432".to_owned()),
            (KURA_METADATA_STORE_READ_CACHE_BYTES, "33554432".to_owned()),
            (
                KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES,
                "33554432".to_owned(),
            ),
        ] {
            merged.insert(key.to_owned(), value);
        }
        Config::from_lookup_with_resources(
            |key| merged.get(key).cloned(),
            HostResources {
                file_descriptor_limit: 65536,
                memory_limit_bytes: ceiling_mib * BYTES_PER_MIB,
                cpu_count: 8,
            },
        )
    }

    const MIB: usize = BYTES_PER_MIB as usize;

    fn anon_cache_bytes(config: &Config) -> u64 {
        (config.rocksdb_block_cache_bytes as u64)
            + config.rocksdb_write_buffer_manager_bytes as u64
            + config.manifest_cache_max_bytes as u64
            + config.snapshot_cache_max_bytes as u64
    }

    // The standard profile (`server/lib/tuist/kura/regions.ex`) is what Air and
    // every unrecognised plan get, and its floor is small enough that the
    // controller-pinned caches used to consume all of it. A zero budget is not a
    // degraded node: every response stream, upload and REAPI materialization is
    // admitted against it, so the pod reports Ready and serves nothing.
    #[test]
    fn the_standard_memory_profile_keeps_an_admission_budget() {
        let config = managed_profile_config(256, 768).expect("standard profile must be runnable");
        let budget = config
            .anon_admission_budget_bytes()
            .expect("a published floor derives a budget");
        assert!(
            budget >= MIN_ANON_ADMISSION_RESERVE_BYTES,
            "standard profile budget was {budget} bytes"
        );
        assert!(config.anon_cache_fit.is_some());
    }

    // The profiles whose floors already cover their caches must come through
    // byte-identical, so the fit cannot reshape an instance that was working.
    #[test]
    fn profiles_with_room_to_spare_are_left_alone() {
        for (floor_mib, ceiling_mib) in [(512, 3072), (1024, 4096), (2048, 4096)] {
            let config = managed_profile_config(floor_mib, ceiling_mib).expect("config");
            assert_eq!(
                config.anon_cache_fit, None,
                "profile {floor_mib}/{ceiling_mib} was fitted"
            );
            assert_eq!(config.rocksdb_block_cache_bytes, 32 * 1024 * 1024);
            assert_eq!(config.rocksdb_write_buffer_manager_bytes, 32 * 1024 * 1024);
            assert_eq!(config.manifest_cache_max_bytes, 32 * 1024 * 1024);
            assert_eq!(config.snapshot_cache_max_bytes, 64 * 1024 * 1024);
        }
    }

    // Kura's own defaults scale with the ceiling, so an instance whose ceiling
    // is several times its floor overruns the floor without the controller
    // pinning anything at all. The fit has to cover that case too, or the
    // budget depends on an orchestrator that happens to publish smaller caches.
    #[test]
    fn ceiling_derived_defaults_are_fitted_to_a_smaller_floor() {
        let mut merged = base_values();
        merged.insert(
            KURA_MEMORY_FLOOR_BYTES.to_owned(),
            (512 * BYTES_PER_MIB).to_string(),
        );
        let config = Config::from_lookup_with_resources(
            |key| merged.get(key).cloned(),
            HostResources {
                file_descriptor_limit: 65536,
                memory_limit_bytes: 3072 * BYTES_PER_MIB,
                cpu_count: 8,
            },
        )
        .expect("config");
        assert!(config.anon_cache_fit.is_some());
        assert!(
            config
                .anon_admission_budget_bytes()
                .expect("floor published")
                >= MIN_ANON_ADMISSION_RESERVE_BYTES
        );
    }

    // Every managed profile fits with room above the minimums, so the clamp only
    // shows itself when one cache is large enough to squeeze the rest onto their
    // floors. Asserting equality there is what gives this test the power to fail
    // if the clamp is dropped; a `>=` against an unclamped fit passes either way.
    #[test]
    fn the_fit_holds_every_cache_at_or_above_its_minimum() {
        let sizes = match fit_anon_caches_to_floor(
            256 * BYTES_PER_MIB,
            [17 * MIB, 17 * MIB, 9 * MIB, 200 * MIB],
        ) {
            AnonCacheFitOutcome::Fitted { sizes, .. } => sizes,
            _ => panic!("caches well over the allowance must be fitted"),
        };
        assert_eq!(sizes[0], MIN_ROCKSDB_BLOCK_CACHE_BYTES);
        assert_eq!(sizes[1], MIN_ROCKSDB_WRITE_BUFFER_POOL_BYTES);
        assert_eq!(sizes[2], MIN_MANIFEST_CACHE_BYTES);
        assert!(sizes[3] > MIN_SNAPSHOT_CACHE_BYTES);

        let config = managed_profile_config(256, 768).expect("config");
        assert!(config.rocksdb_block_cache_bytes >= MIN_ROCKSDB_BLOCK_CACHE_BYTES);
        assert!(config.rocksdb_write_buffer_manager_bytes >= MIN_ROCKSDB_WRITE_BUFFER_POOL_BYTES);
        assert!(config.manifest_cache_max_bytes >= MIN_MANIFEST_CACHE_BYTES);
        assert!(config.snapshot_cache_max_bytes >= MIN_SNAPSHOT_CACHE_BYTES);
    }

    // The per-buffer size and the buffer count are both bounded by the pool, so
    // shrinking the pool without them would leave a config the metadata store
    // rejects at open.
    #[test]
    fn shrinking_the_write_buffer_pool_cascades() {
        let config = managed_profile_config(256, 768).expect("config");
        assert!(config.anon_cache_fit.is_some());
        assert!(
            config.rocksdb_write_buffer_size_bytes <= config.rocksdb_write_buffer_manager_bytes
        );
        assert!(config.rocksdb_max_write_buffer_number >= 2);
        assert!(
            (config.rocksdb_max_write_buffer_number as usize)
                * config.rocksdb_write_buffer_size_bytes
                <= config.rocksdb_write_buffer_manager_bytes
                    + config.rocksdb_write_buffer_size_bytes
        );
    }

    // Shrinking is proportional, so an operator who deliberately enlarged one
    // cache keeps its share of whatever room the floor leaves. Ordering alone
    // does not say that: a policy that drained the three small caches to their
    // minimums and left the rest to the snapshot cache would also come out
    // ordered. The ratio is the property, so compare it by cross-multiplying
    // (integer division makes an equality on the quotient too brittle).
    #[test]
    fn the_fit_shrinks_the_caches_in_proportion() {
        let config = managed_profile_config(256, 768).expect("config");
        // The controller pins the snapshot cache at twice the other three.
        assert_eq!(
            config.snapshot_cache_max_bytes / config.manifest_cache_max_bytes,
            2
        );
        for (fitted, requested) in [
            (config.rocksdb_block_cache_bytes, 32 * MIB),
            (config.rocksdb_write_buffer_manager_bytes, 32 * MIB),
            (config.manifest_cache_max_bytes, 32 * MIB),
            (config.snapshot_cache_max_bytes, 64 * MIB),
        ] {
            let scaled = (config.snapshot_cache_max_bytes as u64) * (requested as u64);
            let reference = (fitted as u64) * (64 * MIB as u64);
            let tolerance = (64 * MIB as u64) * 4;
            assert!(
                scaled.abs_diff(reference) <= tolerance,
                "cache fitted to {fitted} from {requested} is off the shared ratio"
            );
        }
    }

    // A floor too small for the process baseline plus the minimum caches cannot
    // run Kura at all. Refusing at parse time is the honest answer: booting
    // would produce the Ready-but-serving-nothing node this fit exists to
    // prevent, and the message names the one knob that fixes it.
    #[test]
    fn a_floor_too_small_to_run_is_refused() {
        let mut merged = base_values();
        merged.insert(
            KURA_MEMORY_FLOOR_BYTES.to_owned(),
            (128 * BYTES_PER_MIB).to_string(),
        );
        let error = Config::from_lookup_with_resources(
            |key| merged.get(key).cloned(),
            HostResources {
                file_descriptor_limit: 65536,
                memory_limit_bytes: 768 * BYTES_PER_MIB,
                cpu_count: 8,
            },
        )
        .expect_err("a 128 MiB floor cannot run Kura");
        assert!(error.contains(KURA_MEMORY_FLOOR_BYTES), "{error}");
        assert!(error.contains("raise the floor"), "{error}");
    }

    // No floor published means no floor-derived sizing, which is what a
    // self-hosted install or a controller too old to set it gets.
    #[test]
    fn an_unpublished_floor_leaves_the_caches_alone() {
        let config = config_from(&[]).expect("config");
        assert_eq!(config.memory_floor_bytes, None);
        assert_eq!(config.anon_cache_fit, None);
        assert_eq!(config.anon_admission_budget_bytes(), None);
    }

    #[test]
    fn the_fit_lands_within_the_allowance_it_reports() {
        let config = managed_profile_config(256, 768).expect("config");
        let fit = config.anon_cache_fit.expect("fitted");
        assert_eq!(anon_cache_bytes(&config), fit.fitted_bytes);
        assert!(fit.fitted_bytes <= fit.allowance_bytes);
        assert!(fit.fitted_bytes < fit.requested_bytes);
    }

    // Between a floor that cannot spare a quarter of itself and one too small to
    // run at all sits a band that only boots because the fit hands admission
    // back down to its hard minimum. No managed profile lands here, so nothing
    // else covers the branch that keeps such a floor runnable.
    #[test]
    fn a_floor_too_small_for_the_preferred_reserve_still_runs() {
        let caches = [32 * MIB, 32 * MIB, 32 * MIB, 64 * MIB];
        let floor_bytes = 180 * BYTES_PER_MIB;
        let sizes = match fit_anon_caches_to_floor(floor_bytes, caches) {
            AnonCacheFitOutcome::Fitted { sizes, .. } => sizes,
            AnonCacheFitOutcome::Fits => panic!("caches over the allowance must be fitted"),
            AnonCacheFitOutcome::Impossible { .. } => {
                panic!("a floor that can run on the minimum reserve must not be refused")
            }
        };
        // The caches gave up everything above the reserve, so admission lands on
        // exactly the minimum the fallback exists to preserve.
        assert_eq!(
            floor_bytes - PROCESS_ANON_BASELINE_BYTES - sum_cache_bytes(&sizes),
            MIN_ANON_ADMISSION_RESERVE_BYTES
        );
    }

    // The fallback allowance is also what a second fit has to measure against.
    // Checking the preferred allowance instead leaves a config fitted through
    // the fallback reporting a shrink of zero bytes on every restart.
    #[test]
    fn a_fallback_reserve_fit_settles() {
        let sizes = match fit_anon_caches_to_floor(
            180 * BYTES_PER_MIB,
            [32 * MIB, 32 * MIB, 32 * MIB, 64 * MIB],
        ) {
            AnonCacheFitOutcome::Fitted { sizes, .. } => sizes,
            _ => panic!("expected a fitted config"),
        };
        match fit_anon_caches_to_floor(180 * BYTES_PER_MIB, sizes) {
            AnonCacheFitOutcome::Fits => {}
            AnonCacheFitOutcome::Fitted { sizes: again, .. } => {
                panic!("a fitted config was fitted again: {sizes:?} -> {again:?}")
            }
            AnonCacheFitOutcome::Impossible { .. } => panic!("a fitted config became impossible"),
        }
    }

    // One cache large enough to pin the others at their minimums cannot be
    // resolved by scaling once: the bytes freed by the entries that stopped
    // shrinking have to be retaken from the one that did not.
    #[test]
    fn the_fit_redistributes_after_an_entry_pins_at_its_minimum() {
        let allowance = 256 * BYTES_PER_MIB
            - PROCESS_ANON_BASELINE_BYTES
            - (256 * BYTES_PER_MIB / 4).max(MIN_ANON_ADMISSION_RESERVE_BYTES);
        let (sizes, fit) = match fit_anon_caches_to_floor(
            256 * BYTES_PER_MIB,
            [17 * MIB, 17 * MIB, 9 * MIB, 200 * MIB],
        ) {
            AnonCacheFitOutcome::Fitted { sizes, fit } => (sizes, fit),
            _ => panic!("expected a fitted config"),
        };
        // A single proportional pass would have scaled every entry by the same
        // ratio and left the three small ones under their minimums; clamping
        // them back up would then have overshot the allowance.
        assert_eq!(sizes[0], MIN_ROCKSDB_BLOCK_CACHE_BYTES);
        assert_eq!(sizes[1], MIN_ROCKSDB_WRITE_BUFFER_POOL_BYTES);
        assert_eq!(sizes[2], MIN_MANIFEST_CACHE_BYTES);
        assert_eq!(fit.fitted_bytes, sum_cache_bytes(&sizes));
        // The snapshot cache absorbed the shortfall rather than the fit giving up.
        assert_eq!(fit.fitted_bytes, allowance);
    }

    // The metadata-store caches have no upper bound of their own. A wrapping sum
    // panics in debug and, in release, wraps small enough to report that an
    // absurd cache already fits — passing it straight through to the budget the
    // fit exists to protect.
    #[test]
    fn an_absurd_cache_override_is_fitted_rather_than_overflowing() {
        let mut merged = base_values();
        for (key, value) in [
            (KURA_MEMORY_FLOOR_BYTES, (256 * BYTES_PER_MIB).to_string()),
            (KURA_METADATA_STORE_READ_CACHE_BYTES, usize::MAX.to_string()),
            (
                KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES,
                usize::MAX.to_string(),
            ),
        ] {
            merged.insert(key.to_owned(), value);
        }
        let config = Config::from_lookup_with_resources(
            |key| merged.get(key).cloned(),
            HostResources {
                file_descriptor_limit: 65536,
                memory_limit_bytes: 768 * BYTES_PER_MIB,
                cpu_count: 8,
            },
        )
        .expect("an absurd cache must be fitted, not rejected or overflowed");
        assert_eq!(
            config.rocksdb_block_cache_bytes,
            MIN_ROCKSDB_BLOCK_CACHE_BYTES
        );
        assert_eq!(
            config.rocksdb_write_buffer_manager_bytes,
            MIN_ROCKSDB_WRITE_BUFFER_POOL_BYTES
        );
        assert!(
            config
                .anon_admission_budget_bytes()
                .expect("floor published")
                >= MIN_ANON_ADMISSION_RESERVE_BYTES
        );
    }

    // A cache is never grown to reach its minimum, so the floor is not required
    // to cover one either. Charging the fixed minimums regardless refuses an
    // operator running small caches on a floor that fits them with the reserve
    // intact — an outage on a configuration that would have served.
    #[test]
    fn caches_below_their_minimums_are_not_charged_the_minimums() {
        let floor_bytes = 170 * BYTES_PER_MIB;
        let caches = [2 * MIB, 2 * MIB, 2 * MIB, 100 * MIB];
        let sizes = match fit_anon_caches_to_floor(floor_bytes, caches) {
            AnonCacheFitOutcome::Fitted { sizes, .. } => sizes,
            AnonCacheFitOutcome::Fits => panic!("caches over the allowance must be fitted"),
            AnonCacheFitOutcome::Impossible { minimum_bytes, .. } => panic!(
                "refused for needing {minimum_bytes} bytes, more than the {} it was given",
                sum_cache_bytes(&caches)
            ),
        };
        // The three small caches keep what they were given rather than being
        // charged (or raised to) a minimum they never asked for.
        assert_eq!(sizes[0], 2 * MIB);
        assert_eq!(sizes[1], 2 * MIB);
        assert_eq!(sizes[2], 2 * MIB);
        // Charged the fixed 48 MiB instead, this floor has no allowance that
        // covers it and the instance is refused; charged the 8 MiB these caches
        // actually need, it runs with more than the reserve to spare.
        assert!(
            floor_bytes - PROCESS_ANON_BASELINE_BYTES - sum_cache_bytes(&sizes)
                >= MIN_ANON_ADMISSION_RESERVE_BYTES
        );
    }

    // Fitting twice must be a no-op, or a config round-tripped through the
    // parser would shrink a little more each time.
    #[test]
    fn the_fit_is_idempotent() {
        let config = managed_profile_config(256, 768).expect("config");
        match fit_anon_caches_to_floor(
            config.memory_floor_bytes.expect("floor"),
            [
                config.rocksdb_block_cache_bytes,
                config.rocksdb_write_buffer_manager_bytes,
                config.manifest_cache_max_bytes,
                config.snapshot_cache_max_bytes,
            ],
        ) {
            AnonCacheFitOutcome::Fits => {}
            other => panic!(
                "a fitted config was fitted again: {:?}",
                match other {
                    AnonCacheFitOutcome::Fitted { sizes, .. } => format!("{sizes:?}"),
                    _ => "impossible".to_owned(),
                }
            ),
        }
    }

    // The property that matters is round-tripping the whole parser, not just the
    // sizing function: the Fitted branch also re-derives the per-buffer size and
    // the buffer count, so a config re-parsed from its own fitted values has to
    // come back unchanged in those too.
    #[test]
    fn a_fitted_config_reparses_unchanged() {
        let fitted = managed_profile_config(256, 768).expect("config");
        let mut merged = base_values();
        for (key, value) in [
            (KURA_MEMORY_FLOOR_BYTES, (256 * BYTES_PER_MIB).to_string()),
            (
                KURA_SNAPSHOT_CACHE_MAX_BYTES,
                fitted.snapshot_cache_max_bytes.to_string(),
            ),
            (
                KURA_MANIFEST_CACHE_MAX_BYTES,
                fitted.manifest_cache_max_bytes.to_string(),
            ),
            (
                KURA_METADATA_STORE_READ_CACHE_BYTES,
                fitted.rocksdb_block_cache_bytes.to_string(),
            ),
            (
                KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES,
                fitted.rocksdb_write_buffer_manager_bytes.to_string(),
            ),
            (
                KURA_METADATA_STORE_WRITE_BUFFER_BYTES,
                fitted.rocksdb_write_buffer_size_bytes.to_string(),
            ),
            (
                KURA_METADATA_STORE_MAX_WRITE_BUFFERS,
                fitted.rocksdb_max_write_buffer_number.to_string(),
            ),
        ] {
            merged.insert(key.to_owned(), value);
        }
        let reparsed = Config::from_lookup_with_resources(
            |key| merged.get(key).cloned(),
            HostResources {
                file_descriptor_limit: 65536,
                memory_limit_bytes: 768 * BYTES_PER_MIB,
                cpu_count: 8,
            },
        )
        .expect("a fitted config must re-parse");
        assert_eq!(reparsed.anon_cache_fit, None);
        assert_eq!(
            reparsed.snapshot_cache_max_bytes,
            fitted.snapshot_cache_max_bytes
        );
        assert_eq!(
            reparsed.manifest_cache_max_bytes,
            fitted.manifest_cache_max_bytes
        );
        assert_eq!(
            reparsed.rocksdb_block_cache_bytes,
            fitted.rocksdb_block_cache_bytes
        );
        assert_eq!(
            reparsed.rocksdb_write_buffer_manager_bytes,
            fitted.rocksdb_write_buffer_manager_bytes
        );
        assert_eq!(
            reparsed.rocksdb_write_buffer_size_bytes,
            fitted.rocksdb_write_buffer_size_bytes
        );
        assert_eq!(
            reparsed.rocksdb_max_write_buffer_number,
            fitted.rocksdb_max_write_buffer_number
        );
        assert_eq!(
            reparsed.anon_admission_budget_bytes(),
            fitted.anon_admission_budget_bytes()
        );
    }

    #[test]
    fn keyvalue_limit_is_bounded_by_the_inline_replication_ceiling() {
        let at_limit = MAX_INLINE_REPLICATION_BODY_BYTES.to_string();
        let config = config_from(&[(KURA_MAX_KEYVALUE_BYTES, at_limit.as_str())])
            .expect("a key-value limit at the inline ceiling is allowed");
        assert_eq!(
            config.max_keyvalue_bytes as u64,
            MAX_INLINE_REPLICATION_BODY_BYTES
        );

        let over_limit = (MAX_INLINE_REPLICATION_BODY_BYTES + 1).to_string();
        let error = config_from(&[(KURA_MAX_KEYVALUE_BYTES, over_limit.as_str())])
            .expect_err("a key-value limit above the inline ceiling must fail");
        assert!(error.contains(KURA_MAX_KEYVALUE_BYTES));
    }

    // The authorization URL on its own says where to authorize, not that usage
    // should be reported. Treating it as a usage URL half-configures the tuple
    // and stops the node booting, which is what the end-to-end nodes do: they
    // authorize from a token and have no control-plane credentials at all.
    #[test]
    fn the_authorization_url_alone_leaves_usage_reporting_off() {
        let config = config_from(&[(KURA_AUTH_TUIST_URL, "http://127.0.0.1:1")])
            .expect("a node that only authorizes must still start");

        assert!(config.usage.is_none());
    }

    // The configuration the self-hosting guides tell operators to write: the
    // authorization URL plus control-plane credentials, and no
    // KURA_CONTROL_PLANE_URL. Usage reporting reads the same server, so this
    // has to resolve rather than trip the all-or-nothing check.
    #[test]
    fn usage_reporting_accepts_the_authorization_url_as_its_control_plane_url() {
        let config = config_from(&[
            (KURA_AUTH_TUIST_URL, "https://tuist.acme.internal"),
            (KURA_CONTROL_PLANE_CLIENT_ID, "client-id"),
            (KURA_CONTROL_PLANE_CLIENT_SECRET, "client-secret"),
        ])
        .expect("the documented self-hosted configuration must start");

        let usage = config.usage.expect("usage reporting should be configured");
        assert_eq!(usage.control_plane_url, "https://tuist.acme.internal");
    }

    #[test]
    fn an_explicit_control_plane_url_still_wins() {
        let config = config_from(&[
            (KURA_CONTROL_PLANE_URL, "https://usage.acme.internal"),
            (KURA_AUTH_TUIST_URL, "https://tuist.acme.internal"),
            (KURA_CONTROL_PLANE_CLIENT_ID, "client-id"),
            (KURA_CONTROL_PLANE_CLIENT_SECRET, "client-secret"),
        ])
        .expect("config should build");

        let usage = config.usage.expect("usage reporting should be configured");
        assert_eq!(usage.control_plane_url, "https://usage.acme.internal");
    }

    // Credentials without any URL at all is still a half-configured node.
    #[test]
    fn credentials_without_any_server_url_are_still_rejected() {
        let error = config_from(&[
            (KURA_CONTROL_PLANE_CLIENT_ID, "client-id"),
            (KURA_CONTROL_PLANE_CLIENT_SECRET, "client-secret"),
        ])
        .expect_err("credentials with no server URL must fail");

        assert!(error.contains(KURA_CONTROL_PLANE_URL));
    }

    #[test]
    fn from_lookup_reports_all_missing_variables() {
        let error = Config::from_lookup_with_resources(|_| None, TEST_HOST_RESOURCES)
            .expect_err("expected missing config to fail");

        assert!(error.contains(KURA_PORT));
        assert!(error.contains(KURA_INTERNAL_PORT));
        assert!(error.contains(KURA_TENANT_ID));
        assert!(error.contains(KURA_REGION));
        assert!(error.contains(KURA_TMP_DIR));
        assert!(error.contains(KURA_DATA_DIR));
        assert!(error.contains(KURA_NODE_URL));
        // KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT is now optional —
        // unset disables tracing rather than failing config validation.
        assert!(error.contains(KURA_OTEL_SERVICE_NAME));
        assert!(error.contains(KURA_OTEL_DEPLOYMENT_ENVIRONMENT));
    }

    // TUIST-X8-06: on a managed pod `KURA_PEERS` holds the URLs an account's
    // self-hosted nodes chose at enrollment, so it must not extend the names
    // the dial policy lets reach private addresses.
    #[test]
    fn enrolled_peers_are_not_trusted_by_the_managed_dial_policy() {
        let policy = config_from(&[
            (
                KURA_NODE_URL,
                "https://kura-acme-0.kura-acme-headless.kura.svc.cluster.local:7443",
            ),
            (
                KURA_DISCOVERY_DNS_NAME,
                "kura-acme-peers.kura.svc.cluster.local",
            ),
            (
                KURA_PEER_GATEWAY_URL,
                "https://peers.acme.kura.tuist.dev:7443",
            ),
            (
                KURA_PEERS,
                "https://kura.acme.example:7443,https://a.b.tuist.svc.cluster.local:7443",
            ),
            (KURA_INTERNAL_TLS_CA_CERT_PATH, "/etc/kura/peer-tls/ca.pem"),
            (KURA_INTERNAL_TLS_CERT_PATH, "/etc/kura/peer-tls/tls.crt"),
            (KURA_INTERNAL_TLS_KEY_PATH, "/etc/kura/peer-tls/tls.key"),
            ("KURA_PEER_DIAL_POLICY", "enforce"),
        ])
        .expect("managed config should parse")
        .peer_dial_policy
        .expect("policy should be set");
        let private = "10.0.0.7".parse().unwrap();

        assert!(!policy.permits("kura.acme.example", private));
        assert!(!policy.permits("c.d.tuist.svc.cluster.local", private));
        assert!(policy.permits("kura.acme.example", "203.0.114.9".parse().unwrap()));
        for configured in [
            "kura-acme-0.kura-acme-headless.kura.svc.cluster.local",
            "kura-acme-1.kura-acme-headless.kura.svc.cluster.local",
            "kura-acme-peers.kura.svc.cluster.local",
            "peers.acme.kura.tuist.dev",
        ] {
            assert!(policy.permits(configured, private), "{configured}");
        }
    }

    #[test]
    fn from_lookup_derives_resource_defaults_for_optional_tuning() {
        let config =
            config_from(&[]).expect("expected config defaults to derive from host resources");

        assert_eq!(config.internal_port, 7443);
        assert!(config.peers.is_empty());
        assert_eq!(config.file_descriptor_pool_size, 1792);
        assert_eq!(config.file_descriptor_acquire_timeout_ms, 5_000);
        assert_eq!(config.drain_completion_timeout_ms, 240_000);
        assert_eq!(config.segment_handle_cache_size, 224);
        assert_eq!(config.memory_limit_bytes, 1024 * BYTES_PER_MIB);
        assert_eq!(config.memory_soft_limit_bytes, 614 * BYTES_PER_MIB);
        assert_eq!(config.memory_hard_limit_bytes, 870 * BYTES_PER_MIB);
        assert_eq!(
            config.snapshot_cache_max_bytes,
            (153 * BYTES_PER_MIB) as usize
        );
        assert_eq!(
            config.manifest_cache_max_bytes,
            (38 * BYTES_PER_MIB) as usize
        );
        assert_eq!(config.max_keyvalue_bytes, 1024 * 1024);
        assert_eq!(config.rocksdb_max_open_files, 1024);
        assert_eq!(config.rocksdb_max_background_jobs, 6);
        assert_eq!(
            config.rocksdb_block_cache_bytes,
            (32 * BYTES_PER_MIB) as usize
        );
        assert_eq!(
            config.rocksdb_write_buffer_manager_bytes,
            (32 * BYTES_PER_MIB) as usize
        );
        assert_eq!(
            config.rocksdb_write_buffer_size_bytes,
            (8 * BYTES_PER_MIB) as usize
        );
        assert_eq!(config.rocksdb_max_write_buffer_number, 4);
        assert_eq!(
            config.replication_bandwidth_limit_bytes_per_second,
            512 * BYTES_PER_MIB
        );
        assert_eq!(config.tmp_dir_max_bytes, DEFAULT_TMP_DIR_MAX_BYTES);
        assert_eq!(config.multipart_max_active_uploads, None);
        assert_eq!(config.multipart_max_stored_bytes, DEFAULT_TMP_DIR_MAX_BYTES);
        assert_eq!(config.replication_public_latency_target_ms, 100);
        assert_eq!(
            config.accelerated_file_serving,
            AcceleratedFileServingConfig {
                enabled: true,
                mode: AcceleratedFileServingMode::Sendfile,
                max_concurrent: 32,
                chunk_bytes: 1024 * 1024,
            }
        );
        assert_eq!(config.sentry_dsn, None);
        assert_eq!(
            config.request_log_sample_rate,
            DEFAULT_REQUEST_LOG_SAMPLE_RATE
        );
        assert_eq!(
            config.slow_request_threshold_ms,
            DEFAULT_SLOW_REQUEST_THRESHOLD_MS
        );
        assert_eq!(
            config.warning_log_interval_ms,
            DEFAULT_WARNING_LOG_INTERVAL_MS
        );
    }

    #[test]
    fn derived_file_descriptor_defaults_scale_with_high_process_limits() {
        let defaults = DerivedRuntimeDefaults::from_host_resources(HostResources {
            file_descriptor_limit: 16_384,
            memory_limit_bytes: 1024 * 1024 * 1024,
            cpu_count: 6,
        });

        assert_eq!(defaults.file_descriptor_pool_size, 4096);
        assert_eq!(defaults.segment_handle_cache_size, 256);
        assert_eq!(defaults.file_descriptor_acquire_timeout_ms, 5_000);
    }

    #[test]
    fn memory_watermarks_stay_below_small_runtime_limits() {
        let defaults = DerivedRuntimeDefaults::from_host_resources(HostResources {
            file_descriptor_limit: 4096,
            memory_limit_bytes: 128 * BYTES_PER_MIB,
            cpu_count: 2,
        });

        assert_eq!(defaults.memory_soft_limit_bytes, 76 * BYTES_PER_MIB);
        assert_eq!(defaults.memory_hard_limit_bytes, 108 * BYTES_PER_MIB);
        assert!(defaults.memory_hard_limit_bytes < 128 * BYTES_PER_MIB);
    }

    #[test]
    fn from_lookup_preserves_proportional_watermarks_for_small_runtime_limits() {
        let values = base_values();
        let config = Config::from_lookup_with_resources(
            |key| values.get(key).cloned(),
            HostResources {
                file_descriptor_limit: 4096,
                memory_limit_bytes: 256 * BYTES_PER_MIB,
                cpu_count: 2,
            },
        )
        .expect("expected proportional memory defaults to remain valid");

        assert_eq!(config.memory_soft_limit_bytes, 153 * BYTES_PER_MIB);
        assert_eq!(config.memory_hard_limit_bytes, 217 * BYTES_PER_MIB);
    }

    #[test]
    fn from_lookup_keeps_headroom_after_an_explicit_soft_watermark() {
        let mut values = base_values();
        values.insert(
            KURA_MEMORY_SOFT_LIMIT_BYTES.to_owned(),
            (160 * BYTES_PER_MIB).to_string(),
        );
        let config = Config::from_lookup_with_resources(
            |key| values.get(key).cloned(),
            HostResources {
                file_descriptor_limit: 4096,
                memory_limit_bytes: 256 * BYTES_PER_MIB,
                cpu_count: 2,
            },
        )
        .expect("expected the explicit soft watermark to remain valid");

        assert_eq!(config.memory_soft_limit_bytes, 160 * BYTES_PER_MIB);
        assert_eq!(config.memory_hard_limit_bytes, 224 * BYTES_PER_MIB);
    }

    #[test]
    fn anon_admission_budget_subtracts_the_snapshot_cache() {
        let mut values = base_values();
        values.insert(
            KURA_MEMORY_FLOOR_BYTES.to_owned(),
            (1024 * BYTES_PER_MIB).to_string(),
        );
        values.insert(
            KURA_SNAPSHOT_CACHE_MAX_BYTES.to_owned(),
            (256 * BYTES_PER_MIB).to_string(),
        );
        let config = Config::from_lookup_with_resources(
            |key| values.get(key).cloned(),
            HostResources {
                file_descriptor_limit: 4096,
                memory_limit_bytes: 4096 * BYTES_PER_MIB,
                cpu_count: 6,
            },
        )
        .expect("a floor-and-ceiling memory configuration should be valid");

        let untracked = (config.rocksdb_block_cache_bytes as u64)
            .saturating_add(config.rocksdb_write_buffer_manager_bytes as u64)
            .saturating_add(config.manifest_cache_max_bytes as u64)
            .saturating_add(config.snapshot_cache_max_bytes as u64)
            .saturating_add(PROCESS_ANON_BASELINE_BYTES);
        assert_eq!(
            config.anon_admission_budget_bytes(),
            Some(1024 * BYTES_PER_MIB - untracked)
        );
    }

    #[test]
    fn from_lookup_explains_an_explicit_soft_watermark_without_runtime_headroom() {
        let mut values = base_values();
        values.insert(
            KURA_MEMORY_SOFT_LIMIT_BYTES.to_owned(),
            (200 * BYTES_PER_MIB).to_string(),
        );
        let error = Config::from_lookup_with_resources(
            |key| values.get(key).cloned(),
            HostResources {
                file_descriptor_limit: 4096,
                memory_limit_bytes: 256 * BYTES_PER_MIB,
                cpu_count: 2,
            },
        )
        .expect_err("expected the unsafe soft watermark to fail");

        assert!(error.contains(KURA_MEMORY_SOFT_LIMIT_BYTES));
        assert!(error.contains("set both watermarks explicitly"));
    }

    #[test]
    fn from_lookup_parses_overrides() {
        let config = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (
                KURA_PEERS,
                "http://kura-a.example.com:7443, http://kura-b.example.com:7443",
            ),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_DRAIN_COMPLETION_TIMEOUT_MS, "120000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_SNAPSHOT_CACHE_MAX_BYTES, "33554432"),
            (KURA_TMP_DIR_MAX_BYTES, "1073741824"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (KURA_ACCELERATED_FILE_SERVING_ENABLED, "false"),
            (KURA_ACCELERATED_FILE_SERVING_MODE, "splice"),
            (KURA_ACCELERATED_FILE_SERVING_MAX_CONCURRENT, "16"),
            (KURA_ACCELERATED_FILE_SERVING_CHUNK_BYTES, "2097152"),
            (
                KURA_REPLICATION_BANDWIDTH_LIMIT_BYTES_PER_SECOND,
                "10485760",
            ),
            (KURA_REPLICATION_PUBLIC_LATENCY_TARGET_MS, "75"),
            (KURA_MULTIPART_MAX_ACTIVE_UPLOADS, "64"),
            (KURA_MULTIPART_MAX_STORED_BYTES, "536870912"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
            (KURA_REQUEST_LOG_SAMPLE_RATE, "0.25"),
            (KURA_SLOW_REQUEST_THRESHOLD_MS, "15000"),
            (KURA_WARNING_LOG_INTERVAL_MS, "30000"),
        ])
        .expect("expected config overrides to parse");

        assert_eq!(config.port, 4500);
        assert_eq!(config.internal_port, 7443);
        assert_eq!(config.tenant_id, "acme");
        assert_eq!(config.region, "eu_west");
        assert_eq!(config.tmp_dir, PathBuf::from("/tmp/kura"));
        assert_eq!(config.data_dir, PathBuf::from("/tmp/kura-data"));
        assert_eq!(config.node_url, "http://kura.example.com:7443");
        assert_eq!(
            config.peers,
            vec![
                "http://kura-a.example.com:7443".to_owned(),
                "http://kura-b.example.com:7443".to_owned()
            ]
        );
        assert_eq!(config.discovery_dns_name, None);
        assert_eq!(config.peer_tls, None);
        assert_eq!(config.file_descriptor_pool_size, 64);
        assert_eq!(config.file_descriptor_acquire_timeout_ms, 5000);
        assert_eq!(config.drain_completion_timeout_ms, 120000);
        assert_eq!(config.segment_handle_cache_size, 16);
        assert_eq!(config.memory_soft_limit_bytes, 268_435_456);
        assert_eq!(config.memory_hard_limit_bytes, 536_870_912);
        assert_eq!(config.snapshot_cache_max_bytes, 33_554_432);
        assert_eq!(config.tmp_dir_max_bytes, 1_073_741_824);
        assert_eq!(config.manifest_cache_max_bytes, 16_777_216);
        assert_eq!(config.max_keyvalue_bytes, 1_048_576);
        assert_eq!(config.rocksdb_max_open_files, 1024);
        assert_eq!(config.rocksdb_max_background_jobs, 4);
        assert_eq!(config.rocksdb_block_cache_bytes, 32 * 1024 * 1024);
        assert_eq!(config.rocksdb_write_buffer_manager_bytes, 32 * 1024 * 1024);
        assert_eq!(config.rocksdb_write_buffer_size_bytes, 8 * 1024 * 1024);
        assert_eq!(config.rocksdb_max_write_buffer_number, 4);
        assert_eq!(
            config.accelerated_file_serving,
            AcceleratedFileServingConfig {
                enabled: false,
                mode: AcceleratedFileServingMode::Splice,
                max_concurrent: 16,
                chunk_bytes: 2 * 1024 * 1024,
            }
        );
        assert_eq!(
            config.replication_bandwidth_limit_bytes_per_second,
            10_485_760
        );
        assert_eq!(config.replication_public_latency_target_ms, 75);
        assert_eq!(config.multipart_max_active_uploads, Some(64));
        assert_eq!(config.multipart_max_stored_bytes, 536_870_912);
        assert_eq!(config.analytics, None);
        assert_eq!(
            config.otlp_traces_endpoint.as_deref(),
            Some("https://otel.example.com/v1/traces")
        );
        assert_eq!(config.otel_service_name, "kura-eu");
        assert_eq!(config.otel_deployment_environment, "staging");
        assert_eq!(config.sentry_dsn, None);
        assert_eq!(config.request_log_sample_rate, 0.25);
        assert_eq!(config.slow_request_threshold_ms, 15_000);
        assert_eq!(config.warning_log_interval_ms, 30_000);
    }

    #[test]
    fn from_lookup_rejects_invalid_multipart_capacity_overrides() {
        for value in ["0", "-1", "not-a-number"] {
            let error = config_from(&[(KURA_MULTIPART_MAX_ACTIVE_UPLOADS, value)])
                .expect_err("invalid fixed session capacity should fail configuration");
            assert!(error.contains(KURA_MULTIPART_MAX_ACTIVE_UPLOADS));
        }
    }

    #[test]
    fn from_lookup_rejects_invalid_request_log_sample_rates() {
        for value in ["-0.1", "1.1", "NaN", "not-a-number"] {
            let error = config_from(&[(KURA_REQUEST_LOG_SAMPLE_RATE, value)])
                .expect_err("expected invalid request log sample rate to fail");

            assert!(error.contains(KURA_REQUEST_LOG_SAMPLE_RATE));
        }
    }

    #[test]
    fn from_lookup_parses_backfill_margin_percent() {
        let config = config_from(&[]).expect("default backfill margin should be valid");
        assert_eq!(
            config.backfill_margin_percent,
            DEFAULT_BACKFILL_MARGIN_PERCENT
        );

        let config = config_from(&[(KURA_BACKFILL_MARGIN_PERCENT, "25")])
            .expect("an in-range backfill margin should be valid");
        assert_eq!(config.backfill_margin_percent, 25);

        for out_of_range in ["0", "101"] {
            let error = config_from(&[(KURA_BACKFILL_MARGIN_PERCENT, out_of_range)])
                .expect_err("an out-of-range backfill margin must fail");
            assert!(error.contains(KURA_BACKFILL_MARGIN_PERCENT));
        }
    }

    #[test]
    fn from_lookup_parses_backfill_ready_ring_percent() {
        let config = config_from(&[]).expect("default backfill ready percent should be valid");
        assert_eq!(
            config.backfill_ready_ring_percent,
            DEFAULT_BACKFILL_MARGIN_PERCENT / 2,
            "the default derives from the margin, not a fixed value"
        );

        // The derivation follows an overridden margin.
        let config = config_from(&[(KURA_BACKFILL_MARGIN_PERCENT, "30")])
            .expect("an in-range backfill margin should be valid");
        assert_eq!(config.backfill_ready_ring_percent, 15);

        // A 1% margin derives the 1 floor rather than 0.
        let config = config_from(&[(KURA_BACKFILL_MARGIN_PERCENT, "1")])
            .expect("a 1% backfill margin should be valid");
        assert_eq!(config.backfill_ready_ring_percent, 1);

        // An explicit value overrides the derivation.
        let config = config_from(&[
            (KURA_BACKFILL_MARGIN_PERCENT, "30"),
            (KURA_BACKFILL_READY_RING_PERCENT, "60"),
        ])
        .expect("an in-range backfill ready percent should be valid");
        assert_eq!(config.backfill_ready_ring_percent, 60);

        for out_of_range in ["0", "101"] {
            let error = config_from(&[(KURA_BACKFILL_READY_RING_PERCENT, out_of_range)])
                .expect_err("an out-of-range backfill ready percent must fail");
            assert!(error.contains(KURA_BACKFILL_READY_RING_PERCENT));
        }
    }

    #[test]
    fn from_lookup_parses_backfill_batch_bytes() {
        let config = config_from(&[]).expect("default backfill batch bytes should be valid");
        assert_eq!(config.backfill_batch_bytes, DEFAULT_BACKFILL_BATCH_BYTES);

        let config = config_from(&[(KURA_BACKFILL_BATCH_BYTES, "1048576")])
            .expect("an in-range backfill batch threshold should be valid");
        assert_eq!(config.backfill_batch_bytes, 1_048_576);

        let above_ceiling = (BACKFILL_BODIES_BATCH_BYTES + 1).to_string();
        for out_of_range in ["0", above_ceiling.as_str()] {
            let error = config_from(&[(KURA_BACKFILL_BATCH_BYTES, out_of_range)])
                .expect_err("an out-of-range backfill batch threshold must fail");
            assert!(error.contains(KURA_BACKFILL_BATCH_BYTES));
        }
    }

    #[test]
    fn cas_capacity_bytes_defaults_to_unset() {
        let config = config_from(&[]).expect("expected config to parse");

        assert_eq!(config.cas_capacity_bytes, None);
    }

    #[test]
    fn from_lookup_parses_cas_capacity_bytes_override() {
        let config = config_from(&[(KURA_CAS_CAPACITY_BYTES, "21474836480")])
            .expect("expected cas capacity config to parse");

        assert_eq!(config.cas_capacity_bytes, Some(21_474_836_480));
    }

    #[test]
    fn from_lookup_rejects_invalid_cas_capacity_bytes() {
        let error = config_from(&[(KURA_CAS_CAPACITY_BYTES, "invalid")])
            .expect_err("expected invalid cas capacity to be rejected");
        assert!(error.contains(KURA_CAS_CAPACITY_BYTES));

        let error = config_from(&[(KURA_CAS_CAPACITY_BYTES, "0")])
            .expect_err("expected zero cas capacity to be rejected");
        assert!(error.contains(KURA_CAS_CAPACITY_BYTES));
    }

    #[test]
    fn from_lookup_parses_node_location_overrides() {
        let config = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_NODE_COUNTRY, " fr "),
            (KURA_NODE_SUBDIVISION, " fr-idf "),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect("expected node location config to parse");

        assert_eq!(config.node_country_override.as_deref(), Some("fr"));
        assert_eq!(config.node_subdivision_override.as_deref(), Some("fr-idf"));
    }

    #[test]
    fn from_lookup_reports_invalid_port() {
        let error = config_from(&[
            (KURA_PORT, "invalid"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "invalid"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "invalid"),
            (KURA_DRAIN_COMPLETION_TIMEOUT_MS, "invalid"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "invalid"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "invalid"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "invalid"),
            (KURA_SNAPSHOT_CACHE_MAX_BYTES, "invalid"),
            (KURA_TMP_DIR_MAX_BYTES, "invalid"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "invalid"),
            (KURA_MAX_KEYVALUE_BYTES, "invalid"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "invalid"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "invalid"),
            (KURA_METADATA_STORE_READ_CACHE_BYTES, "invalid"),
            (KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES, "invalid"),
            (KURA_METADATA_STORE_WRITE_BUFFER_BYTES, "invalid"),
            (KURA_METADATA_STORE_MAX_WRITE_BUFFERS, "invalid"),
            (KURA_ACCELERATED_FILE_SERVING_ENABLED, "invalid"),
            (KURA_ACCELERATED_FILE_SERVING_MODE, "uring"),
            (KURA_ACCELERATED_FILE_SERVING_MAX_CONCURRENT, "invalid"),
            (KURA_ACCELERATED_FILE_SERVING_CHUNK_BYTES, "invalid"),
            (KURA_REPLICATION_BANDWIDTH_LIMIT_BYTES_PER_SECOND, "invalid"),
            (KURA_REPLICATION_PUBLIC_LATENCY_TARGET_MS, "invalid"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect_err("expected invalid port to fail");

        assert!(error.contains(KURA_PORT));
        assert!(error.contains("valid u16"));
        assert!(error.contains(KURA_FILE_DESCRIPTOR_POOL_SIZE));
        assert!(error.contains(KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS));
        assert!(error.contains(KURA_DRAIN_COMPLETION_TIMEOUT_MS));
        assert!(error.contains(KURA_SEGMENT_HANDLE_CACHE_SIZE));
        assert!(error.contains(KURA_MEMORY_SOFT_LIMIT_BYTES));
        assert!(error.contains(KURA_MEMORY_HARD_LIMIT_BYTES));
        assert!(error.contains(KURA_SNAPSHOT_CACHE_MAX_BYTES));
        assert!(error.contains(KURA_TMP_DIR_MAX_BYTES));
        assert!(error.contains(KURA_MANIFEST_CACHE_MAX_BYTES));
        assert!(error.contains(KURA_MAX_KEYVALUE_BYTES));
        assert!(error.contains(KURA_METADATA_STORE_MAX_OPEN_FILES));
        assert!(error.contains(KURA_METADATA_STORE_MAX_BACKGROUND_JOBS));
        assert!(error.contains(KURA_METADATA_STORE_READ_CACHE_BYTES));
        assert!(error.contains(KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES));
        assert!(error.contains(KURA_METADATA_STORE_WRITE_BUFFER_BYTES));
        assert!(error.contains(KURA_METADATA_STORE_MAX_WRITE_BUFFERS));
        assert!(error.contains(KURA_ACCELERATED_FILE_SERVING_ENABLED));
        assert!(error.contains(KURA_ACCELERATED_FILE_SERVING_MODE));
        assert!(error.contains(KURA_ACCELERATED_FILE_SERVING_MAX_CONCURRENT));
        assert!(error.contains(KURA_ACCELERATED_FILE_SERVING_CHUNK_BYTES));
        assert!(error.contains(KURA_REPLICATION_BANDWIDTH_LIMIT_BYTES_PER_SECOND));
        assert!(error.contains(KURA_REPLICATION_PUBLIC_LATENCY_TARGET_MS));
    }

    #[test]
    fn relaxed_durability_is_opt_in_and_bounded() {
        let parse = |value: &str| {
            config_from(&[(KURA_RELAXED_DURABILITY_SYNC_INTERVAL_MS, value)])
                .map(|config| config.relaxed_durability_sync_interval_ms)
        };
        assert_eq!(
            config_from(&[])
                .unwrap()
                .relaxed_durability_sync_interval_ms,
            None
        );
        assert_eq!(parse("0"), Ok(None));
        assert_eq!(parse("1000"), Ok(Some(1000)));
        assert_eq!(parse("60000"), Ok(Some(60_000)));
        for invalid in ["60001", "-1", "soon"] {
            assert!(
                parse(invalid)
                    .expect_err("expected an invalid interval to fail")
                    .contains(KURA_RELAXED_DURABILITY_SYNC_INTERVAL_MS)
            );
        }
    }

    #[test]
    fn from_lookup_rejects_zero_tmp_dir_max_bytes() {
        let error = config_from(&[(KURA_TMP_DIR_MAX_BYTES, "0")])
            .expect_err("expected zero tmp dir budget to fail");

        assert!(error.contains(KURA_TMP_DIR_MAX_BYTES));
        assert!(error.contains("must be greater than 0"));
    }

    #[test]
    fn from_lookup_rejects_zero_accelerated_file_serving_limits() {
        let error = config_from(&[
            (KURA_ACCELERATED_FILE_SERVING_MAX_CONCURRENT, "0"),
            (KURA_ACCELERATED_FILE_SERVING_CHUNK_BYTES, "0"),
        ])
        .expect_err("expected invalid accelerated file serving limits to fail");

        assert!(error.contains(KURA_ACCELERATED_FILE_SERVING_MAX_CONCURRENT));
        assert!(error.contains(KURA_ACCELERATED_FILE_SERVING_CHUNK_BYTES));
    }

    #[test]
    fn from_lookup_parses_optional_discovery_dns_name() {
        let config = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEER_GATEWAY_URL, "http://peer.kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_DISCOVERY_DNS_NAME, "kura-ring.internal"),
            (KURA_GLOBAL_DISCOVERY_DNS_NAME, "acme.kura-peers.internal"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect("expected config overrides to parse");

        assert_eq!(
            config.discovery_dns_name.as_deref(),
            Some("kura-ring.internal")
        );
        assert_eq!(
            config.global_discovery_dns_name.as_deref(),
            Some("acme.kura-peers.internal")
        );
        assert_eq!(
            config.peer_gateway_url.as_deref(),
            Some("http://peer.kura.example.com:7443")
        );
    }

    #[test]
    fn peer_topology_is_opt_in_and_requires_mtls() {
        assert!(config_from(&[]).unwrap().peer_topology.is_none());
        assert!(
            config_from(&[("KURA_PEER_TOPOLOGY", r#"{"provider":"ovh"}"#)])
                .unwrap_err()
                .contains("requires both private_network and private_url")
        );
        let topology = r#"{"provider":"ovh","private_network":"vrack-1","private_url":"https://node.private:7443"}"#;
        assert!(
            config_from(&[("KURA_PEER_TOPOLOGY", topology)])
                .unwrap_err()
                .contains("requires peer mTLS")
        );
        let config = config_from(&[
            ("KURA_PEER_TOPOLOGY", topology),
            (KURA_NODE_URL, "https://node.private:7443"),
            (KURA_PEERS, "https://other.private:7443"),
            (KURA_INTERNAL_TLS_CA_CERT_PATH, "/ca.pem"),
            (KURA_INTERNAL_TLS_CERT_PATH, "/cert.pem"),
            (KURA_INTERNAL_TLS_KEY_PATH, "/key.pem"),
        ])
        .unwrap();
        assert_eq!(
            config.peer_topology.unwrap().private_network.as_deref(),
            Some("vrack-1")
        );
        assert!(
            config_from(&[(
                "KURA_PEER_TOPOLOGY",
                r#"{"provider":"ovh","private_url":"http://public"}"#
            )])
            .is_err()
        );
    }

    #[test]
    fn from_lookup_parses_optional_analytics_config() {
        let config = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (KURA_METADATA_STORE_READ_CACHE_BYTES, "33554432"),
            (KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES, "50331648"),
            (KURA_METADATA_STORE_WRITE_BUFFER_BYTES, "8388608"),
            (KURA_METADATA_STORE_MAX_WRITE_BUFFERS, "6"),
            (KURA_ANALYTICS_SERVER_URL, "https://tuist.dev/"),
            (KURA_ANALYTICS_SIGNING_KEY, "secret-key"),
            (KURA_ANALYTICS_BATCH_SIZE, "25"),
            (KURA_ANALYTICS_BATCH_TIMEOUT_MS, "1500"),
            (KURA_ANALYTICS_QUEUE_CAPACITY, "250"),
            (KURA_ANALYTICS_REQUEST_TIMEOUT_MS, "3000"),
            (KURA_ANALYTICS_CIRCUIT_BREAKER_FAILURE_THRESHOLD, "3"),
            (KURA_ANALYTICS_CIRCUIT_BREAKER_OPEN_MS, "45000"),
            (KURA_ANALYTICS_OUTBOX_MAX_ENTRIES, "50000"),
            (KURA_ANALYTICS_OUTBOX_MAX_BYTES, "134217728"),
            (KURA_ANALYTICS_OUTBOX_MAX_BATCH_BYTES, "262144"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect("expected analytics config to parse");

        assert_eq!(
            config.analytics,
            Some(AnalyticsConfig {
                server_url: "https://tuist.dev".into(),
                signing_key: "secret-key".into(),
                batch_size: 25,
                batch_timeout_ms: 1_500,
                queue_capacity: 250,
                request_timeout_ms: 3_000,
                circuit_breaker_failure_threshold: 3,
                circuit_breaker_open_ms: 45_000,
                outbox_max_entries: 50_000,
                outbox_max_bytes: 128 * 1024 * 1024,
                outbox_max_batch_bytes: 256 * 1024,
            })
        );
        assert_eq!(config.rocksdb_block_cache_bytes, 32 * 1024 * 1024);
        assert_eq!(config.rocksdb_write_buffer_manager_bytes, 48 * 1024 * 1024);
        assert_eq!(config.rocksdb_write_buffer_size_bytes, 8 * 1024 * 1024);
        assert_eq!(config.rocksdb_max_write_buffer_number, 6);
    }

    #[test]
    fn from_lookup_rejects_outbox_batch_ceiling_above_the_byte_cap() {
        // Codex adversarial review: an operator who shrinks the byte cap
        // without touching the per-batch ceiling could otherwise land a
        // single batch that alone overshoots the disk budget by an order
        // of magnitude (the byte-cap check runs before the append and
        // can pass on an empty outbox). Fail fast at config parse time.
        let error = config_from(&[
            (KURA_ANALYTICS_SERVER_URL, "https://tuist.dev/"),
            (KURA_ANALYTICS_SIGNING_KEY, "secret-key"),
            (KURA_ANALYTICS_OUTBOX_MAX_BYTES, "100000"),
            (KURA_ANALYTICS_OUTBOX_MAX_BATCH_BYTES, "1048576"),
        ])
        .expect_err("per-batch ceiling above byte cap must fail configuration");
        assert!(error.contains(KURA_ANALYTICS_OUTBOX_MAX_BATCH_BYTES));
        assert!(error.contains(KURA_ANALYTICS_OUTBOX_MAX_BYTES));
    }

    #[test]
    fn from_lookup_parses_optional_sentry_dsn() {
        let config = config_from(&[(
            KURA_SENTRY_DSN,
            "https://public@example.ingest.sentry.io/12345",
        )])
        .expect("expected sentry dsn to parse");

        assert_eq!(
            config.sentry_dsn.as_deref(),
            Some("https://public@example.ingest.sentry.io/12345")
        );
    }

    #[test]
    fn from_lookup_reads_optional_sentry_pulse_dsn() {
        let config = config_from(&[(
            KURA_SENTRY_PULSE_DSN,
            " http://sentry:secret@pulse.observability:4000/v1/sentry/kura/1 ",
        )])
        .expect("expected sentry pulse dsn to be accepted");
        assert_eq!(
            config.sentry_pulse_dsn.as_deref(),
            Some("http://sentry:secret@pulse.observability:4000/v1/sentry/kura/1")
        );

        let config = config_from(&[(KURA_SENTRY_PULSE_DSN, "not-a-sentry-dsn")])
            .expect("an invalid sentry pulse dsn must not fail configuration");
        assert_eq!(config.sentry_pulse_dsn.as_deref(), Some("not-a-sentry-dsn"));
    }

    #[test]
    fn from_lookup_moves_the_sentry_pulse_dsn_to_tls_with_its_ca_unless_overridden() {
        let dsn = (
            KURA_SENTRY_PULSE_DSN,
            "http://sentry:secret@pulse.observability:4000/v1/sentry/kura/1",
        );
        let ca = (
            KURA_SENTRY_PULSE_CA_CERT_PEM,
            " -----BEGIN CERTIFICATE-----\n",
        );

        let config = config_from(&[dsn, ca]).expect("a pulse CA must be accepted");
        assert_eq!(
            config.sentry_pulse_dsn.as_deref(),
            Some("https://sentry:secret@pulse.observability:4000/v1/sentry/kura/1")
        );
        assert_eq!(
            config.sentry_pulse_ca_pem.as_deref(),
            Some("-----BEGIN CERTIFICATE-----")
        );

        for value in ["off", " off\n"] {
            let config = config_from(&[dsn, ca, (KURA_SENTRY_PULSE_TLS_OVERRIDE, value)])
                .expect("the override must be accepted");
            assert_eq!(config.sentry_pulse_dsn.as_deref(), Some(dsn.1));
            assert_eq!(config.sentry_pulse_ca_pem, None);
        }

        let config = config_from(&[dsn, ca, (KURA_SENTRY_PULSE_TLS_OVERRIDE, "")])
            .expect("an empty override must be accepted");
        assert!(config.sentry_pulse_dsn.unwrap().starts_with("https://"));

        let config = config_from(&[dsn]).expect("no CA keeps the dsn");
        assert_eq!(config.sentry_pulse_dsn.as_deref(), Some(dsn.1));
        assert_eq!(config.sentry_pulse_ca_pem, None);
    }

    #[test]
    fn from_lookup_rejects_invalid_sentry_dsn() {
        let error = config_from(&[(KURA_SENTRY_DSN, "not-a-sentry-dsn")])
            .expect_err("expected invalid sentry dsn to fail");

        assert!(error.contains(KURA_SENTRY_DSN));
        assert!(error.contains("valid Sentry DSN"));
    }

    #[test]
    fn from_lookup_requires_complete_analytics_config() {
        let error = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (KURA_ANALYTICS_SERVER_URL, "https://tuist.dev"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect_err("expected partial analytics config to fail");

        assert!(error.contains(KURA_ANALYTICS_SERVER_URL));
        assert!(error.contains(KURA_ANALYTICS_SIGNING_KEY));
    }

    #[test]
    fn from_lookup_requires_segment_handle_cache_headroom() {
        let error = config_from(&[
            (KURA_PORT, "4000"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "16"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "128"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "2"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect_err("expected equal segment handle cache size to fail");

        assert!(error.contains(KURA_SEGMENT_HANDLE_CACHE_SIZE));
        assert!(error.contains(KURA_FILE_DESCRIPTOR_POOL_SIZE));
    }

    #[test]
    fn from_lookup_requires_manifest_cache_to_leave_memory_headroom() {
        let error = config_from(&[
            (KURA_PORT, "4000"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "16"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "8"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "1048576"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "2097152"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "1048576"),
            (KURA_MAX_KEYVALUE_BYTES, "262144"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "128"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "2"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect_err("expected manifest cache size at soft limit to fail");

        assert!(error.contains(KURA_MANIFEST_CACHE_MAX_BYTES));
        assert!(error.contains(KURA_MEMORY_SOFT_LIMIT_BYTES));
    }

    #[test]
    fn from_lookup_parses_peer_tls_config() {
        let config = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "https://kura.example.com:7443"),
            (
                KURA_PEERS,
                "https://kura-a.example.com:7443, https://kura-b.example.com:7443",
            ),
            (KURA_INTERNAL_PORT, "7443"),
            (KURA_INTERNAL_TLS_CA_CERT_PATH, "/etc/kura/peer-ca.pem"),
            (KURA_INTERNAL_TLS_CERT_PATH, "/etc/kura/peer.pem"),
            (KURA_INTERNAL_TLS_KEY_PATH, "/etc/kura/peer.key"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect("expected peer tls config to parse");

        assert_eq!(config.internal_port, 7443);
        assert_eq!(
            config.peer_tls,
            Some(PeerTlsConfig {
                ca_cert_path: PathBuf::from("/etc/kura/peer-ca.pem"),
                cert_path: PathBuf::from("/etc/kura/peer.pem"),
                key_path: PathBuf::from("/etc/kura/peer.key"),
            })
        );
    }

    #[test]
    fn from_lookup_parses_public_tls_config() {
        let config = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_INTERNAL_PORT, "7443"),
            (KURA_PUBLIC_TLS_CERT_PATH, "/etc/kura/public-tls/tls.crt"),
            (KURA_PUBLIC_TLS_KEY_PATH, "/etc/kura/public-tls/tls.key"),
            (KURA_HTTPS_PORT, "4443"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect("expected public tls config to parse");

        assert_eq!(
            config.public_tls,
            Some(PublicTlsConfig {
                cert_path: PathBuf::from("/etc/kura/public-tls/tls.crt"),
                key_path: PathBuf::from("/etc/kura/public-tls/tls.key"),
            })
        );
        assert_eq!(config.https_port, 4443);
    }

    #[test]
    fn from_lookup_defaults_https_port_when_unset() {
        let config = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_INTERNAL_PORT, "7443"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect("expected config without public tls to parse");

        assert!(config.public_tls.is_none());
        assert_eq!(config.https_port, DEFAULT_HTTPS_PORT);
    }

    #[test]
    fn from_lookup_leaves_gateway_grpc_port_unset_by_default() {
        let config = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_INTERNAL_PORT, "7443"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect("expected config without a gateway gRPC port to parse");

        assert_eq!(config.gateway_grpc_port, None);
    }

    #[test]
    fn from_lookup_parses_gateway_grpc_port() {
        let config = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_INTERNAL_PORT, "7443"),
            (KURA_GATEWAY_GRPC_PORT, "4501"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect("expected config with a gateway gRPC port to parse");

        assert_eq!(config.gateway_grpc_port, Some(4501));
    }

    #[test]
    fn from_lookup_rejects_gateway_grpc_port_colliding_with_other_ports() {
        let error = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_INTERNAL_PORT, "7443"),
            (KURA_GATEWAY_GRPC_PORT, "4500"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect_err("expected a gateway gRPC port colliding with KURA_PORT to fail");

        assert!(error.contains(KURA_GATEWAY_GRPC_PORT));
        assert!(error.contains(KURA_PORT));

        let error = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_INTERNAL_PORT, "7443"),
            (KURA_GATEWAY_GRPC_PORT, "7443"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect_err("expected a gateway gRPC port colliding with KURA_INTERNAL_PORT to fail");

        assert!(error.contains(KURA_GATEWAY_GRPC_PORT));
        assert!(error.contains(KURA_INTERNAL_PORT));
    }

    #[test]
    fn from_lookup_requires_complete_public_tls_config() {
        let error = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_INTERNAL_PORT, "7443"),
            (KURA_PUBLIC_TLS_CERT_PATH, "/etc/kura/public-tls/tls.crt"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect_err("expected incomplete public tls config to fail");

        assert!(error.contains(KURA_PUBLIC_TLS_CERT_PATH));
        assert!(error.contains(KURA_PUBLIC_TLS_KEY_PATH));
    }

    #[test]
    fn from_lookup_rejects_https_port_colliding_with_other_ports() {
        let error = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_INTERNAL_PORT, "7443"),
            (KURA_PUBLIC_TLS_CERT_PATH, "/etc/kura/public-tls/tls.crt"),
            (KURA_PUBLIC_TLS_KEY_PATH, "/etc/kura/public-tls/tls.key"),
            (KURA_HTTPS_PORT, "4500"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect_err("expected colliding https port to fail");

        assert!(error.contains(KURA_HTTPS_PORT));
        assert!(error.contains(KURA_PORT));
    }

    #[test]
    fn from_lookup_requires_complete_peer_tls_config() {
        let error = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "https://kura.example.com:7443"),
            (KURA_PEERS, "https://kura-a.example.com:7443"),
            (KURA_INTERNAL_PORT, "7443"),
            (KURA_INTERNAL_TLS_CA_CERT_PATH, "/etc/kura/peer-ca.pem"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect_err("expected incomplete peer tls config to fail");

        assert!(error.contains(KURA_INTERNAL_TLS_CA_CERT_PATH));
        assert!(error.contains(KURA_INTERNAL_TLS_CERT_PATH));
        assert!(error.contains(KURA_INTERNAL_TLS_KEY_PATH));
    }

    #[test]
    fn from_lookup_requires_https_peer_urls_when_peer_tls_enabled() {
        let error = config_from(&[
            (KURA_PORT, "4500"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "eu_west"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://kura.example.com:7443"),
            (KURA_PEERS, "http://kura-a.example.com:7443"),
            (KURA_INTERNAL_PORT, "7443"),
            (KURA_INTERNAL_TLS_CA_CERT_PATH, "/etc/kura/peer-ca.pem"),
            (KURA_INTERNAL_TLS_CERT_PATH, "/etc/kura/peer.pem"),
            (KURA_INTERNAL_TLS_KEY_PATH, "/etc/kura/peer.key"),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "64"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "16"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "1024"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "4"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "https://otel.example.com/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-eu"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "staging"),
        ])
        .expect_err("expected non-https peer urls to fail");

        assert!(error.contains(KURA_NODE_URL));
        assert!(error.contains("https"));
        assert!(error.contains("peer URL"));
    }

    #[tokio::test]
    async fn ensure_directories_creates_expected_layout() {
        let temp_dir = tempdir().expect("failed to create temp dir");
        let mut config = config_from(&[
            (KURA_PORT, "4000"),
            (KURA_TENANT_ID, "acme"),
            (KURA_REGION, "local"),
            (KURA_TMP_DIR, "/tmp/kura"),
            (KURA_DATA_DIR, "/tmp/kura-data"),
            (KURA_NODE_URL, "http://127.0.0.1:7443"),
            (KURA_PEERS, ""),
            (KURA_FILE_DESCRIPTOR_POOL_SIZE, "32"),
            (KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS, "5000"),
            (KURA_SEGMENT_HANDLE_CACHE_SIZE, "8"),
            (KURA_MEMORY_SOFT_LIMIT_BYTES, "268435456"),
            (KURA_MEMORY_HARD_LIMIT_BYTES, "536870912"),
            (KURA_MANIFEST_CACHE_MAX_BYTES, "16777216"),
            (KURA_MAX_KEYVALUE_BYTES, "1048576"),
            (KURA_METADATA_STORE_MAX_OPEN_FILES, "256"),
            (KURA_METADATA_STORE_MAX_BACKGROUND_JOBS, "2"),
            (
                KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT,
                "http://127.0.0.1:4318/v1/traces",
            ),
            (KURA_OTEL_SERVICE_NAME, "kura-local"),
            (KURA_OTEL_DEPLOYMENT_ENVIRONMENT, "local"),
        ])
        .expect("expected config to parse");
        config.tmp_dir = temp_dir.path().join("tmp");
        config.data_dir = temp_dir.path().join("data");

        // Pre-seed stale staging (as a crashed previous run leaves behind) plus a
        // real data file, to prove ensure_directories reclaims the former without
        // touching the latter.
        let stale = config.tmp_dir.join("bootstrap").join("leftover");
        let stale_backfill = config.tmp_dir.join("backfill").join("bodies-leftover");
        let kept = config.data_dir.join("rocksdb").join("CURRENT");
        fs::create_dir_all(stale.parent().unwrap()).await.unwrap();
        fs::create_dir_all(stale_backfill.parent().unwrap())
            .await
            .unwrap();
        fs::create_dir_all(kept.parent().unwrap()).await.unwrap();
        fs::write(&stale, b"stale").await.unwrap();
        fs::write(&stale_backfill, b"stale").await.unwrap();
        fs::write(&kept, b"keep").await.unwrap();

        config
            .ensure_data_dir_for_lock()
            .await
            .expect("failed to create data directory");
        let data_dir_lock =
            DataDirLock::acquire(&config.data_dir).expect("failed to acquire test writer lock");
        config
            .ensure_directories(&data_dir_lock)
            .await
            .expect("failed to create Kura directories");

        assert!(config.tmp_dir.join("uploads").exists());
        assert!(config.tmp_dir.join("parts").exists());
        assert!(config.tmp_dir.join("backfill").exists());
        assert!(
            !config.tmp_dir.join("bootstrap").exists(),
            "the retired legacy walker's staging directory must not be recreated"
        );
        assert!(config.data_dir.join("rocksdb").exists());
        assert!(config.data_dir.join("blobs").exists());
        assert!(config.data_dir.join("segments").exists());
        assert!(config.data_dir.join("multipart").exists());

        assert!(
            !stale.exists(),
            "stale staging must be reclaimed on startup"
        );
        assert!(
            !stale_backfill.exists(),
            "stale backfill spool must be reclaimed on startup"
        );
        assert!(kept.exists(), "persistent data must be preserved");

        let active = config.tmp_dir.join("uploads").join("active");
        fs::write(&active, b"in-flight").await.unwrap();
        assert!(
            DataDirLock::acquire(&config.data_dir).is_err(),
            "a second runtime must fail before staging cleanup"
        );
        assert!(
            active.exists(),
            "the rejected runtime must not remove the active owner's staging"
        );
    }
}
