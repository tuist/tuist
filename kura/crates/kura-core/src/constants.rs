// Xcode compilation-cache outputs have a heavy tail (fat debug-info objects,
// asset-catalog outputs). At 25 MiB that tail could never publish, so the
// affected tasks missed on every rebuild AND re-attempted the doomed upload
// each time, which made the cache net-negative for app-shaped projects.
// Uploads stream to the budgeted tmp dir (never RAM), so the binding ceiling
// is MAX_SEGMENT_BYTES; 256 MiB stays well under it.
pub const MAX_XCODE_BYTES: u64 = 256 * 1024 * 1024;
// Gradle entries have the same kind of tail: Android resource linking and
// artifact transforms of native-binary jars pack 100-256 MiB of media and
// already-compressed binaries. The Gradle plugin has no limit of its own: it
// reads the 413 this produces and skips entries that large for the build.
pub const MAX_GRADLE_BYTES: u64 = 256 * 1024 * 1024;
pub const MAX_MODULE_PART_BYTES: u64 = 10 * 1024 * 1024;
pub const MAX_MODULE_TOTAL_BYTES: u64 = 2 * 1024 * 1024 * 1024;
pub const MAX_SEGMENT_BYTES: u64 = 512 * 1024 * 1024;
pub const MAX_REPLICATION_BODY_BYTES: u64 = 4 * MAX_SEGMENT_BYTES;
// How far a replicated `version_ms` may run ahead of this node's clock.
// Last-writer-wins and namespace tombstones compare versions with no expiry,
// so a version far in the future outranks every later write until the clock
// reaches it, and one at u64::MAX never does. Honest peers stamp from
// NTP-synced clocks and skew alerts fire at 10 minutes (replication design
// §4.6), so an hour refuses nothing a healthy mesh sends.
pub const MAX_REPLICATED_VERSION_AHEAD_MS: u64 = 60 * 60 * 1000;
pub const DEFAULT_TMP_DIR_MAX_BYTES: u64 = 4 * MAX_REPLICATION_BODY_BYTES;
pub const DESIRED_OLD_SEGMENTS: usize = 1;
pub const DESIRED_CURRENT_SEGMENTS: usize = 2;
pub const DESIRED_NEW_SEGMENTS: usize = 2;
// CAS capacity policy. When KURA_CAS_CAPACITY_BYTES is unset the segment-ring
// budget derives from the data-dir filesystem size; the max-percent ceiling
// also applies to configured values so rotation (which appends a new segment
// before evicting the oldest one) can never run the disk full. The legacy
// 1/2/2 generation counts above remain the floor, so nodes without disk-size
// information keep today's behavior.
pub const CAS_CAPACITY_DEFAULT_DISK_PERCENT: u64 = 50;
pub const CAS_CAPACITY_MAX_DISK_PERCENT: u64 = 80;
pub const MAX_DESIRED_SEGMENTS: usize = 16_384;
pub const ROCKSDB_BYTES_PER_SYNC: u64 = 1024 * 1024;
pub const ROCKSDB_WAL_BYTES_PER_SYNC: u64 = 1024 * 1024;
/// Obsolete WAL files RocksDB keeps for reuse; together with the WAL bound this caps
/// retained WAL at the memtable budget plus this many files.
pub const ROCKSDB_RECYCLE_LOG_FILE_NUM: usize = 4;

pub const ROCKSDB_LEVEL0_SLOWDOWN_TRIGGER: i32 = 20;
pub const ROCKSDB_LEVEL0_STOP_TRIGGER: i32 = 36;
/// Range deletes a `key_value` memtable holds before RocksDB flushes it, since
/// overlapping tombstones fragment quadratically. Well above the handful a
/// healthy memtable carries.
pub const ROCKSDB_MEMTABLE_MAX_RANGE_DELETIONS: u32 = 256;
pub const ROCKSDB_SOFT_PENDING_COMPACTION_BYTES: u64 = 64 * 1024 * 1024 * 1024;
pub const ROCKSDB_HARD_PENDING_COMPACTION_BYTES: u64 = 256 * 1024 * 1024 * 1024;
pub const DEFAULT_MULTIPART_UPLOAD_TTL_MS: u64 = 24 * 60 * 60 * 1000;
pub const DEFAULT_MULTIPART_JANITOR_INTERVAL_MS: u64 = 10 * 60 * 1000;
// REAPI action-cache entries are append-only from the client's perspective
// (every source change publishes new keys), so a recency sweep is what bounds
// the namespace keyspace. An expired entry costs its next reader one
// recompile + republish, which also refreshes it fleet-wide; the deletes-per-
// sweep cap smooths the first sweep over a store that never expired anything.
pub const REAPI_ACTION_CACHE_TTL_MS: u64 = 30 * 24 * 60 * 60 * 1000;
pub const REAPI_ACTION_CACHE_EXPIRY_INTERVAL_MS: u64 = 6 * 60 * 60 * 1000;
pub const REAPI_ACTION_CACHE_EXPIRY_MAX_DELETES: usize = 100_000;
// Content types an uploaded action result is stored under. The second marks one
// uploaded without the module hint, as Bazel's are: only module lookups backfill,
// so the eviction cascade deletes it with its blob even when another region
// wrote it. The content type carries this because every release replicates it.
// An entry from a binary that predates the marker has the first and is kept.
pub const ACTION_RESULT_CONTENT_TYPE: &str = "application/x-protobuf";
pub const NON_MODULE_ACTION_RESULT_CONTENT_TYPE: &str = "application/x-protobuf; kind=reapi";
// How long an action-cache entry whose blob is missing is left alone, counted
// from its version: replication can deliver an entry before its blobs.
pub const ACTION_CACHE_MISSING_BLOB_GRACE_MS: u64 = 60 * 60 * 1000;
// An action-cache entry the eviction cascade kept for on-demand backfill (its
// writer is another region, its blob left this node) is deleted this long
// after it was first kept unless a module lookup backfilled it or a newer
// version replaced it. It is dead metadata until then, and the 30-day TTL above
// let it pile up. Three days covers a pool that skips a weekend;
// `KURA_ACTION_CACHE_KEPT_TTL_MS` overrides it.
pub const DEFAULT_ACTION_CACHE_KEPT_TTL_MS: u64 = 3 * 24 * 60 * 60 * 1000;
// Longest wait between kept-entry sweeps; a shorter TTL sweeps more often.
// Sweeping hourly splits a day's expired entries into short passes.
pub const ACTION_CACHE_KEPT_SWEEP_MAX_INTERVAL_MS: u64 = 60 * 60 * 1000;
// Longest wait between backlog counts. A count reads every kept entry's row, so
// it runs less often than the sweep, which reads only what has expired.
pub const ACTION_CACHE_KEPT_COUNT_MAX_INTERVAL_MS: u64 = 6 * 60 * 60 * 1000;
// Markers handled per batch; each batch commits before the next is read.
pub const ACTION_CACHE_KEPT_SWEEP_BATCH: usize = 1024;
// Most kept entries the sweep resolves per second. Resting as long as each
// batch took bounds CPU, not disk traffic: once lookups got cheap, a sweep under
// a tight memory limit read and wrote about 50 MiB/s and evicted the pages
// serving needs.
pub const ACTION_CACHE_KEPT_MAX_ENTRIES_PER_SEC: u64 = 2_000;
// The kept-entry migration and sweep stop below this much free disk, and the next
// pass carries on. Their writes and tombstones grow RocksDB until compaction
// catches up, and RocksDB stops accepting writes on a full volume. One segment
// above the two that rotation needs before it refuses writes
// (`segment_rotation_required_bytes`), and one below the four that pressure
// reclamation refills to, so a pass can still run on a full pod.
pub const ACTION_CACHE_KEPT_MIN_FREE_BYTES: u64 = 3 * MAX_SEGMENT_BYTES;
// Wait before kept-entry work that stopped for low disk space tries again.
// Rotation frees segments within seconds, and a full pod that waited a whole
// sweep interval each time would never clear its backlog.
pub const ACTION_CACHE_KEPT_LOW_SPACE_RETRY_MS: u64 = 60 * 1000;
// Wait before the first kept-entry sweep after startup. A whole sweep interval
// here would starve the sweep on a pod that restarts more often than that.
pub const ACTION_CACHE_KEPT_FIRST_SWEEP_DELAY_MS: u64 = 5 * 60 * 1000;
// Clients re-publish an entry's unchanged manifest when a per-key lookup
// reveals it fell out of the snapshot's size-capped wire view (the view ranks
// by version, which publish-dedup never refreshes). The damping window keeps
// a fleet of cold machines from stampeding version bumps for the same entry:
// an identical re-publish only applies when the stored version has aged past
// it — one refresh per entry per window fleet-wide.
pub const REAPI_ACTION_CACHE_REFRESH_DAMPING_MS: u64 = 24 * 60 * 60 * 1000;
// How many manifest READS a trunk-scoped snapshot build may pay per entry it is
// allowed to keep. Not rows examined: a row carrying its branch answers the trunk
// filter from the key, so rejecting feature churn costs a sequential step over a
// compact CF and is deliberately not counted here. What this bounds is the random
// read into the manifests CF, which is the work, and which only rows written
// before the branch was recorded (plus stale rows) still need.
//
// So the walk itself is bounded by the namespace's prefix rather than by this,
// and that is the intended trade: bounding the walk would truncate the trunk view
// under exactly the feature churn this scoping exists to see through, which is
// the bug the branch-keyed rows fixed. The reads are what had to be bounded, and
// they are. Generous on purpose: a backstop against a namespace with a large
// pre-branch backlog, not a tuning knob, and one that trips it logs how far it
// walked to get there.
pub const ACTION_CACHE_TRUNK_SCAN_FACTOR: usize = 8;
pub const SEGMENT_FREE_SPACE_MARGIN: u64 = 2;
pub const DEFAULT_USAGE_WINDOW_SECS: u64 = 60;
pub const DEFAULT_USAGE_FLUSH_INTERVAL_MS: u64 = 60_000;
pub const DEFAULT_USAGE_DELIVERY_INTERVAL_MS: u64 = 5_000;
pub const DEFAULT_USAGE_BATCH_SIZE: usize = 1_000;
pub const DEFAULT_USAGE_MAX_BUCKETS: usize = 10_000;
pub const DEFAULT_USAGE_OUTBOX_MAX_DEPTH: usize = 100_000;

// Ceilings a peer-facing listing page is read under: the response body a
// requester will buffer, and the row count it will accept in one page.
pub const MAX_PEER_PAGE_BYTES: u64 = 32 * 1024 * 1024;
pub const MAX_PEER_PAGE_ITEMS: usize = 2048;
pub const MAX_INLINE_REPLICATION_BODY_BYTES: u64 = 4 * 1024 * 1024;
// Ceilings on one batched push request (`PUT /_internal/replicate/artifacts`)
// from a peer on a pre-pull release, which is the only sender left.
pub const REPLICATION_BATCH_MAX_ITEMS: usize = 512;
pub const REPLICATION_BATCH_MAX_BYTES: u64 = 8 * 1024 * 1024;
pub const RESPONSE_STREAM_CHUNK_BYTES: usize = 512 * 1024;
pub const RESPONSE_STREAM_SEND_BUFFER_BYTES: usize = 64 * 1024;
pub const RESPONSE_STREAM_MIN_CHUNK_BYTES: usize = 8 * 1024;
pub const RESPONSE_STREAM_ENCODING_OVERHEAD_BYTES: usize = 16;

pub fn response_stream_chunk_bytes(body_bytes: u64) -> usize {
    body_bytes
        .min(RESPONSE_STREAM_CHUNK_BYTES as u64)
        .max(RESPONSE_STREAM_MIN_CHUNK_BYTES as u64) as usize
}

pub fn encoded_response_stream_chunk_bytes(body_bytes: u64) -> usize {
    response_stream_chunk_bytes(body_bytes)
        .saturating_add(RESPONSE_STREAM_ENCODING_OVERHEAD_BYTES)
        .div_ceil(RESPONSE_STREAM_MIN_CHUNK_BYTES)
        .saturating_mul(RESPONSE_STREAM_MIN_CHUNK_BYTES)
}
// Backfill horizon margin (KURA_BACKFILL_MARGIN_PERCENT default): the share
// of the age-ordered segment ring, counted from the newest, whose boundary
// segment's seal-time stat becomes the horizon. The margin's share of the
// ring's time span is the backfill window's structural slack — a peer absence
// shorter than that span is always re-covered. 40% matches the "new" band
// under the legacy 1:2:2 old/current/new ring ratio, so on a warm ordered
// ring the default slack is exactly the new band.
pub const DEFAULT_BACKFILL_MARGIN_PERCENT: u64 = 40;

/// Default for `KURA_BACKFILL_READY_RING_PERCENT` — the segment-ring fullness
/// at which a node still running its initial backfill cycle marks itself
/// ready. Derived as half the backfill margin (margin 40 → ready at 20)
/// rather than fixed: the margin's share of the ring is the recency band a
/// backfill re-covers first, so half of it is data the node has provably
/// caught up on before taking traffic, and retuning the margin per mesh moves
/// the readiness point with it. Floored at 1 so a 1% margin cannot derive a
/// zero threshold (which would mark every cold node ready immediately).
pub const fn default_backfill_ready_ring_percent(margin_percent: u64) -> u64 {
    let derived = margin_percent / 2;
    if derived == 0 { 1 } else { derived }
}
// Backfill index maintenance-stamp cadence. Each stamp is one tiny put of the
// DB's latest sequence number into `backfill/meta/last_maintained_seq`; a
// short cadence keeps the unclean-shutdown staleness slack (below) small.
pub const BACKFILL_SEQ_STAMP_INTERVAL_MS: u64 = 5_000;
// Sequence-number slack for rollback-window staleness detection after an
// UNCLEAN shutdown (after a clean-shutdown stamp, any gap at all triggers a
// rebuild). The gap a crash legitimately leaves is the sequence numbers
// consumed between the last periodic stamp and the crash: every key in every
// WriteBatch consumes one, an artifact apply writes ~10 keys, and replication
// bursts have been observed in the tens of thousands of applies per second —
// so one 5s stamp interval can legitimately consume a few million sequence
// numbers. The slack must exceed that per-interval burst or a crash under
// load triggers a spurious multi-hour rebuild. The cost of the margin is the
// documented residual band: a crash immediately followed by a pre-AB binary
// window that writes fewer than this many sequence numbers goes undetected
// on that boot (known limitation; the common rollback shape — drain, roll
// back, roll forward — is fully covered by the clean-shutdown stamp instead).
// The band is bounded cumulatively, not per boot: each forgiven sub-slack gap
// is added to the persisted `backfill/meta/forgiven_seqs` ledger, and once
// the running total exceeds this same slack the next boot rebuilds anyway —
// so repeated crash→foreign-window→reboot cycles can never push the total
// undetected exposure past one slack's worth of sequence numbers. The ledger
// resets on any full rebuild and on a gap-free clean-shutdown boot.
pub const BACKFILL_SEQ_STAMP_SLACK_SEQS: u64 = 8_000_000;
// Per-chunk row budget for the one-off backfill index build. The build resumes
// each chunk from a key cursor with a fresh short-lived iterator: one
// long-lived iterator would pin a RocksDB snapshot for the whole scan (hours
// on multi-million-entry nodes), blocking compaction of everything written
// since it opened.
pub const BACKFILL_INDEX_BUILD_CHUNK_ROWS: usize = 4_096;
// How many rows a CAS eviction scans between yields, counting BOTH the
// segment-index rows and the blob-ref rows of every cascade the scan starts
// against one shared budget. Per-scan budgets were the first attempt and do not
// bound anything: the cascade counter restarts on each blob, so 255 artifacts
// each cascading 200 reverse rows walks ~51,000 rows without either scan
// reaching the stride. The scan is entirely synchronous RocksDB work (a manifest
// read per artifact, plus a reverse-row prefix scan and an inline-bytes read and
// decode per cascaded action-cache entry), so without a yield one eviction parks
// a runtime worker for its whole duration. Smaller than the snapshot gate's stride because each row here costs
// several reads rather than one cache hit.
//
// Note the different shape from `BACKFILL_INDEX_BUILD_CHUNK_ROWS` above, which
// answers an overlapping problem the other way. That build chunks and reopens
// so no iterator outlives a chunk; an eviction yields inside one long-lived
// `iterator_cf` instead, which pins its implicit snapshot across every yield
// and so holds it marginally longer than before. That is deliberate, for two
// reasons. The cascade has to stage every delete into one atomic batch or an
// entry is left pointing at a blob that is already gone, so resuming from a key
// cursor is not available here. And the exposure is bounded by one segment's
// artifact index, tens of thousands of rows, rather than the millions the
// backfill build walks, so pinning a snapshot for it does not reach the
// compaction-blocking scale that shaped the constant above. Revisit if segments
// ever grow far past `MAX_SEGMENT_BYTES` worth of small artifacts.
pub const SEGMENT_EVICTION_YIELD_ROWS: usize = 256;
// Eviction candidates read per blocking task, and the write-lock stripes the
// reclamation worker holds between commits. One bound for both: a run of
// candidates is read under its locks, and a commit ends the run.
pub const SEGMENT_EVICTION_CANDIDATE_RUN: usize = 32;
// Retired segments a rotating request may leave queued for the reclamation
// worker instead of evicting them itself. With the one the worker is evicting,
// this bounds retired-but-unreclaimed disk to two segments.
pub const SEGMENT_RETIREMENT_HANDOFF_BACKLOG: usize = 1;
// Payload ceiling of one segment-eviction write batch, and so of how much
// memtable a single eviction can pin at once.
//
// The comment above is still right that a blob and the action-cache entries
// cascading off it must land in ONE atomic batch, or an entry is left pointing
// at a blob that is already gone (#12152). It does not follow that two
// different blobs must share a batch, and treating it as if it did is what
// made one eviction stage its whole 512 MiB segment index plus every cascade
// as a single write: ~130k deletes, ~20 MB of memtable, committed in one call
// against a pool that is 32 MiB on managed instances. That saturated the pool
// and stalled every writer inside RocksDB (#12556).
//
// So the batch is committed in chunks. Splitting inside a blob's cascade is
// legal too, which is the part that is easy to get wrong: #12152's invariant is
// ONE-DIRECTIONAL. It forbids an *entry* outliving its blob, not a blob
// outliving its entries. `evict_segment` therefore commits a blob's cascaded
// entries first and stages the blob's own rows only afterwards, so a chunk
// boundary can fall anywhere without ever publishing a blob deletion ahead of
// an entry that references it. Checking the budget only between blobs, as the
// first version of this did, left the real ceiling at `budget + one blob's
// entire cascade` — unbounded in exactly the dimension that saturated the pool,
// since a common output blob is referenced by very many action results.
//
// 2 MiB of payload is roughly 4-6 MiB of memtable once tombstone overhead is
// counted, which stays clear of even the 16 MiB floor the pool clamps to. The
// commits are `sync = false`, so the extra ones cost a memtable insert and a
// WAL append each, not an fsync. Keeping chunks small also keeps the copy in
// `Store::commit_eviction_chunk` cheap.
pub const SEGMENT_EVICTION_MAX_BATCH_BYTES: usize = 2 * 1024 * 1024;
// Byte ceiling of one backfill bodies batch: the sum of body bytes one
// `POST /_internal/backfill/bodies` response may carry, and the per-entry
// oversized cutoff (entries larger than this route to the per-artifact
// endpoint). The requester composes batches from listed sizes against this
// SAME constant and the serving side enforces it — sender and receiver limits
// pinned to one definition so they can never diverge (the inline-413 lesson:
// a receive limit keyed off a different constant than the send path 413'd
// every 1–4 MiB inline artifact and poisoned replication passes).
pub const BACKFILL_BODIES_BATCH_BYTES: u64 = 32 * 1024 * 1024;
// Tuple-count bound for one bodies request, shared by the requester (batch
// composition) and the serving side (request validation). Bounds the request
// JSON and the per-frame header overhead of a batch composed entirely of tiny
// entries.
pub const MAX_BACKFILL_BODIES_ENTRIES: usize = 65_536;
// Read cap for the bodies request JSON itself. Sized for
// MAX_BACKFILL_BODIES_ENTRIES tuples of (kind name, 64-char hex id,
// version_ms) with JSON overhead.
pub const MAX_BACKFILL_BODIES_REQUEST_BYTES: u64 = 16 * 1024 * 1024;
// Requester-side byte threshold for composing one bodies batch
// (KURA_BACKFILL_BATCH_BYTES default), and the oversized cutoff above which a
// listed entry routes to the per-artifact endpoint up front. Defaults to the
// shared response ceiling so batches arrive as full as the serving side will
// ever stream them; config parsing rejects values above the ceiling because
// entries between the two bounds would compose into batches the serving side
// bounces back as fetch-individually frames. The value itself is a
// deferred-to-implementation measurement: it is finalized against real Bazel
// small-artifact profiles in the e2e throughput check and a staging mesh
// before the tuist flag flip.
pub const DEFAULT_BACKFILL_BATCH_BYTES: u64 = BACKFILL_BODIES_BATCH_BYTES;
// Deadline for a composed-but-unfilled bodies batch. Bazel workloads list
// hundreds of thousands of tiny entries, so a byte threshold alone could park
// claimed tuples in a half-full batch for as long as listing keeps paginating;
// the interval bounds the listing-to-apply latency of every claimed tuple.
// Compiled rather than env-exposed: a timing internal with no per-mesh
// geometry dependence (same standard as the retry backoff bounds below).
pub const BACKFILL_BATCH_FLUSH_INTERVAL_MS: u64 = 1_000;
// Records per phase-3 group commit of one backfill bodies batch: staged
// applies (segmented and inline alike) commit through ONE shared non-sync
// WriteBatch per group of up to this many records, instead of one WriteBatch
// per record. A live cold-node pass showed the per-record commits dominating
// disk IOPS (~4,110 WAL appends per batch at 85–92% device utilization for
// only 25–35 MB/s); grouping cuts that to ~ceil(records / this) appends. The
// value bounds three things at once: how many artifact write-lock stripes one
// group holds across its commit (lock-hold time for concurrent live writers),
// how large the shared WriteBatch grows (inline bodies ride inside it), and
// how much work a mid-commit failure re-lists. 64 matches the write-lock
// stripe count — one group can at worst sweep every stripe once (inline
// bytes are additionally bounded by the spooled batch itself, at most
// BACKFILL_BODIES_BATCH_BYTES across ALL groups of a batch). Compiled rather
// than env-exposed: a durability-batching internal with no per-mesh geometry
// dependence.
pub const BACKFILL_APPLY_GROUP_RECORDS: usize = 64;
// Bounded backoff for budget-exempt retryable peer responses (index building,
// endpoint-absent, peer busy, tmp budget, generic Retry-After backpressure).
// The pass retries without failing and reports cumulative retry-sleep time so
// the lifecycle layer can enforce the per-peer wall-clock cap.
pub const BACKFILL_RETRY_BACKOFF_BASE_MS: u64 = 250;
pub const BACKFILL_RETRY_BACKOFF_MAX_MS: u64 = 5_000;
// Capacity of the lister→fetcher claimed-tuple queue inside one backfill
// pass. A full queue blocks the listing walk, which bounds how many claimed
// tuples a pass can hold un-fetched (claim-set growth and re-list cost after
// a failure) while still letting listing run well ahead of body transfers.
pub const BACKFILL_FETCH_QUEUE_TUPLES: usize = 4_096;
// Per-peer failure budget for the initial join cycle: how many budget-charged
// pass failures (hard errors plus wall-clock-cap conversions) one peer may
// accumulate before it stops counting toward the node's "backfilling" state.
// Keyed by peer identity and never reset within the cycle — a flapping peer
// that reset its own budget would hold first readiness open forever, the
// exact livelock class the backfill redesign removes. Sized so routine
// transience (a rolling peer restart costs one or two charges) never
// exhausts it, while the worst case bounds the cycle at budget × max pass
// backoff per peer. Background retries continue after exhaustion.
pub const BACKFILL_INITIAL_CYCLE_FAILURE_BUDGET: u32 = 5;
// Bounded backoff between passes over a peer whose previous pass was
// budget-charged. Distinct from BACKFILL_RETRY_BACKOFF_* (which paces
// request retries inside a pass): this paces whole-pass retries, including
// the metered background retries that continue after budget exhaustion.
pub const BACKFILL_PASS_RETRY_BACKOFF_BASE_MS: u64 = 5_000;
pub const BACKFILL_PASS_RETRY_BACKOFF_MAX_MS: u64 = 300_000;
// How often a link whose peer predates pull probes it again. A rolling
// upgrade of that peer is the event being waited for, and until the probe
// lands nothing carries the upgraded peer's writes to this node; the probe
// itself is one request answered 404 or one listing page.
pub const SYNC_UNSUPPORTED_REPROBE_MS: u64 = 30_000;
// Retention for per-peer `backfill/wm/` watermark rows, judged by the row's
// completion-time `refreshed_at` against the local clock. A live peer that
// completes no pass for 90 days is pathological; the cost of a GC'd row is
// one unbounded-window listing re-walk on the next pass, not a correctness
// loss. A GC delete racing a late completion write is benign (the row
// resurrects and is GC'd again).
pub const BACKFILL_WATERMARK_RETENTION_MS: u64 = 90 * 24 * 60 * 60 * 1000;
// How often watermark GC runs, piggybacked on the maintenance-stamp loop (it
// also runs once at startup). The keyspace is tens of tiny rows, so daily is
// generous.
pub const BACKFILL_WATERMARK_GC_INTERVAL_MS: u64 = 24 * 60 * 60 * 1000;

pub const ROCKSDB_CF_MANIFESTS: &str = "manifests";

pub const ROCKSDB_CF_KEY_VALUE: &str = "key_value";
pub const ROCKSDB_CF_NAMESPACE_ARTIFACTS: &str = "project_artifacts";
pub const ROCKSDB_CF_NAMESPACE_TOMBSTONES: &str = "namespace_tombstones";
pub const ROCKSDB_CF_MULTIPART_UPLOADS: &str = "multipart_uploads";
pub const ROCKSDB_CF_OUTBOX: &str = "outbox";
pub const ROCKSDB_CF_USAGE_OUTBOX: &str = "usage_outbox";
// Shared durable outbox for cache analytics (gradle-cache, xcode-cache,
// reapi-cache). This declaration lands one release before any producer
// routes through it: the store opens with an explicit descriptor list, so
// a rollback to a binary that has never heard of this CF cannot open the
// database. Shipping the declaration alone lets the release become the
// oldest supported version before PR #2 adds the outbox module and PR #3
// wires the first producer. Empty for the life of this release.
pub const ROCKSDB_CF_ANALYTICS_OUTBOX: &str = "analytics_outbox";
pub const ROCKSDB_CF_SEGMENT_ARTIFACTS: &str = "segment_artifacts";
pub const ROCKSDB_CF_SEGMENT_STATE: &str = "segment_state";
/// Per-namespace index of REAPI action-cache entries ordered newest-first
/// (the key embeds `!version_ms`), so the snapshot reconcile reads exactly
/// its entry cap instead of scanning the whole namespace — point-reading
/// millions of blob manifests just to filter them out took tens of minutes
/// on production namespaces and every snapshot fetch timed out against it.
/// Backfilled lazily per namespace on first use.
pub const ROCKSDB_CF_ACTION_CACHE_INDEX: &str = "action_cache_index";

// ---- Pull-based replication (docs/replication-design.md) ----

/// `KURA_SYNC_FEED_MAX_ROWS` default: rows the arrival feed retains before it
/// drops its oldest (design §3.1, §10). At ~100 B a row this is ~100 MB
/// logical; it must hold the writes that land during the longest backward
/// pass a sibling can need, or recovery loops.
pub const DEFAULT_SYNC_FEED_MAX_ROWS: u64 = 1_000_000;
/// Feed rows below the lowest consumer cursor are trimmed once at least this
/// many have accumulated; a range delete per request would be wasteful and a
/// wall of point tombstones is what the explicit floor exists to avoid.
pub const SYNC_FEED_TRIM_BATCH_ROWS: u64 = 1_024;
/// `KURA_SYNC_LONG_POLL_SECS` default: how long a forward read blocks with
/// nothing to return. Below the peer client's 30 s idle read timeout so an
/// idle long-poll never races it (implementation decision D-8).
pub const DEFAULT_SYNC_LONG_POLL_SECS: u64 = 25;
/// Upper bound a requester may ask for.
pub const SYNC_LONG_POLL_MAX_SECS: u64 = 60;
/// `KURA_SYNC_PASS_START_BUFFER_MS` default: how far below the region
/// watermark a backward pass starts (design §4.4).
pub const DEFAULT_SYNC_PASS_START_BUFFER_MS: u64 = 10 * 60 * 1000;
/// `KURA_SYNC_REGION_SETTLE_MS` default: the ascending region read lists no
/// entry younger than this against the serving node's clock, so a commit
/// that lands out of `version_ms` order inside the window is never skipped
/// (implementation decision D-6).
pub const DEFAULT_SYNC_REGION_SETTLE_MS: u64 = 2_000;
/// `KURA_SYNC_FEED_STALE_PEER_SECS` default: a feed consumer unseen for this
/// long no longer pins the trim floor, and a feed with no consumer for this
/// long switches off. Matches the control plane's stale-peer window.
pub const DEFAULT_SYNC_FEED_STALE_PEER_SECS: u64 = 30 * 60;
/// `KURA_SYNC_DRAIN_MARGIN_MS` default: what the departing node keeps back
/// from the drain timeout so the sibling wait never eats the process exit.
pub const DEFAULT_SYNC_DRAIN_MARGIN_MS: u64 = 5_000;
/// Re-check cadence of an idle long-poll, the bound on a missed wake.
pub const SYNC_LONG_POLL_RECHECK_MS: u64 = 1_000;
/// How long the internal listener's open connections get to finish once
/// shutdown stops it accepting, instead of the whole drain budget. Matches the
/// peer client's 30 s idle read timeout: a transfer that has made no progress
/// for that long is already abandoned by the peer reading it, and a response
/// no peer reads holds its HTTP/2 stream open until the budget runs out.
pub const INTERNAL_SHUTDOWN_GRACE_SECS: u64 = 30;
/// Ceiling of `kura_region_listing_bound_lag_seconds`. The serving bound is
/// a wall-clock instant and is `0` while a replica link bounds the listing
/// whole (design §4.1), so an unclamped `now − bound` would report the epoch;
/// the gauge saturates here instead, and the value doubles as the "held
/// whole" reading.
pub const REGION_LISTING_BOUND_LAG_MAX_SECONDS: u64 = 24 * 60 * 60;
/// `KURA_SYNC_PEER_BODIES_SLOTS_PER_PEER` default: bodies requests one peer
/// identity may hold in flight on this node's serving side (design §11.1).
pub const DEFAULT_SYNC_PEER_BODIES_SLOTS_PER_PEER: u64 = 1;
/// Floor of the derived peer-serving aggregate (design §11.1): the node
/// serves at most `max(this, visible peers × slots per peer)` bodies requests
/// in flight unless `KURA_SYNC_PEER_SERVING_MAX_INFLIGHT` pins it. Above the
/// bound the node answers `503` rather than queueing, so a receiver backs off
/// or skips. The floor absorbs requesters the membership view does not count
/// yet: a peer a tick ahead of the view, or one that cannot be dialled back.
pub const SYNC_PEER_SERVING_MIN_INFLIGHT: u64 = 8;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn response_stream_chunks_follow_payload_size_with_bounded_allocation_granularity() {
        assert_eq!(
            response_stream_chunk_bytes(0),
            RESPONSE_STREAM_MIN_CHUNK_BYTES
        );
        assert_eq!(response_stream_chunk_bytes(32 * 1024), 32 * 1024);
        assert_eq!(
            response_stream_chunk_bytes(u64::MAX),
            RESPONSE_STREAM_CHUNK_BYTES
        );
        assert_eq!(
            encoded_response_stream_chunk_bytes(0),
            RESPONSE_STREAM_MIN_CHUNK_BYTES * 2
        );
        assert_eq!(
            encoded_response_stream_chunk_bytes(RESPONSE_STREAM_CHUNK_BYTES as u64),
            RESPONSE_STREAM_CHUNK_BYTES + RESPONSE_STREAM_MIN_CHUNK_BYTES
        );
    }
}
