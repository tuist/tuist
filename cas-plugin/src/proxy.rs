//! The per-machine proxy: one long-lived process owns the REAPI channel,
//! the resolved-key map, the global known-local set, and all publications.
//! Compiler processes stay thin (one unix-socket round trip per cache miss),
//! which is what keeps warm builds near the local-CAS floor: any fixed
//! per-process cost is multiplied by thousands of short-lived frontends.
//!
//! The proxy opens the same on-disk local CAS the compilers use (the store
//! is multi-process by design) and materializes fetched graphs into it
//! before answering a resolve, so consumers' demand loads are local hits.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet, VecDeque};
use std::os::unix::fs::MetadataExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex, RwLock};
use std::time::{Duration, Instant, UNIX_EPOCH};

use crate::prefetch::Prefetcher;
use crate::proxy_proto::{
    parse_publish_wait_payload, read_request, write_response, Request, OP_DRAIN, OP_FETCH_OBJECT,
    OP_INVALIDATE, OP_PREPARE_ACTION, OP_PRUNE, OP_PUBLISH, OP_PUBLISH_WAIT, OP_RESOLVE,
    SATURATED_ERROR, STATUS_ERROR, STATUS_HIT, STATUS_MISS, STORE_STALL_ERROR,
};
use crate::reapi::{self, ManifestEntry, Remote, RemoteConfig};
use crate::token::TokenProvider;
use crate::types::*;
use crate::upstream::Upstream;
use crate::PublishRecord;

#[cfg(test)]
#[path = "../tests/support/replay_cache.rs"]
mod replay_cache;

// Bounds for the per-path in-memory caches so a long-lived (machine-wide,
// launchd-managed) proxy cannot grow without limit across many builds. They
// are correctness-preserving caches — clearing only forces a re-resolve or a
// re-check, never a wrong answer — so clearing on overflow is safe. The caps sit
// well above a single warm build's working set (a warm build touches ~1.9M
// known-local digests total, i.e. ~60k per shard), so within-build warmth is
// preserved and only cross-build accumulation is reclaimed.
/// How often the proxy re-asks where the account's cache is.
///
/// Well inside the drain a region gets when an account's cache is placed
/// elsewhere, so a move is picked up while the old region is still serving and
/// nothing has to fail first. This process is a per-machine daemon and can
/// outlive several such moves.
pub const ENDPOINT_REFRESH_INTERVAL: Duration = Duration::from_secs(600);

/// How soon a resolution that prefers another endpoint over a healthy current
/// one is asked again. The move happens only if the second answer agrees.
pub const ENDPOINT_CONFIRM_INTERVAL: Duration = Duration::from_secs(60);

/// How soon a proxy with no endpoint at all asks again. Every build until an
/// endpoint is found runs without a remote.
pub const ENDPOINT_ABSENT_INTERVAL: Duration = Duration::from_secs(10);

/// How often the proxy checks whether an endpoint resolution is due.
pub const ENDPOINT_RESOLUTION_TICK: Duration = Duration::from_millis(250);

#[derive(Debug, PartialEq, Eq)]
enum EndpointVerdict {
    Keep,
    Confirm,
    Move,
}

/// What to do with a resolution given the endpoint in force.
///
/// The CLI picks by one latency probe per endpoint, so a single bad probe of a
/// healthy endpoint makes it pick a far one. The current endpoint is therefore
/// left at once only when the account is no longer served from it, or when it
/// does not answer; any other disagreement has to be repeated by the next
/// resolution first.
fn endpoint_verdict(
    current: &str,
    resolved: &crate::endpoint::ResolvedEndpoint,
    candidate: Option<&str>,
    current_reachable: impl FnOnce() -> bool,
) -> EndpointVerdict {
    use crate::endpoint::same_endpoint;

    if same_endpoint(current, &resolved.url) {
        return EndpointVerdict::Keep;
    }
    if resolved.lists(current) == Some(false) {
        return EndpointVerdict::Move;
    }
    if candidate.is_some_and(|candidate| same_endpoint(candidate, &resolved.url)) {
        return EndpointVerdict::Move;
    }
    if !current_reachable() {
        return EndpointVerdict::Move;
    }
    EndpointVerdict::Confirm
}

const MAX_RESOLVED: usize = 1_000_000;
const MAX_KNOWN_LOCAL_PER_SHARD: usize = 250_000;
const MAX_PUBLISH_CACHE: usize = 500_000;
// Retained fetch instructions are ~100B each, so the cap is a ~100MB memory
// backstop a real workload never reaches (the CLI fixture peaks at ~37k). A
// cleared map self-heals per object through the snapshot fallback in
// `fetch_object`.
const MAX_PENDING_OBJECTS: usize = 1_000_000;
/// One entry per value graph the remote could not fully produce. A healthy
/// remote makes none; a badly degraded one makes at most one per resolved key,
/// so this is sized to hold a whole warm build's worth and still be a cap.
const MAX_WITHHELD_ROOTS: usize = 100_000;
/// How deep demand repair may chase references or withheld roots before it
/// gives up and withholds. Value graphs are shallow, and a chain this long means
/// something pathological rather than a graph, so the cap is a stack backstop
/// rather than a tuning knob.
const MAX_REPAIR_DEPTH: usize = 64;

// Snapshot refresh cadence and cache bounds (see `refresh_snapshots`).
// Default cadence for the incremental (watermark-scoped) snapshot delta of an
// active instance, overridable via TUIST_CAS_SNAPSHOT_DELTA_INTERVAL (seconds).
// A delta is a cheap fetch of only the trunk entries newer than what we hold,
// so this trades trunk freshness against a small periodic round trip.
const SNAPSHOT_DELTA_INTERVAL_DEFAULT_SECS: u64 = 10 * 60;
// How long a FETCH_OBJECT with no registered instruction waits for the
// instance's snapshot to arrive before answering not-found (it runs on a
// compiler worker thread, which demand fetches already block on network I/O).
const SNAPSHOT_FETCH_WAIT: Duration = Duration::from_secs(20);
const SNAPSHOT_FULL_INTERVAL: Duration = Duration::from_secs(30 * 60);
// How stale a snapshot may be and still answer a resolve from its own copy of
// the keyspace, measured from the last FULL fetch and never the last delta:
// deltas only ADD, so only the full fetch re-applies the server's eviction
// gate, and a view kept current by deltas alone goes on advertising keys the
// remote has already dropped.
//
// It matters here and not on the per-key path because the per-key path is
// gated at the server on every call — kura refuses to serve an ActionResult
// whose blobs are gone. The snapshot bypasses that: it is a bulk dump, gated
// once when the index was built. So the client's copy is the ONLY thing
// standing between an evicted entry and a compiler that will fail the build on
// it, and how recently it was gated is the whole of its authority.
//
// Twice the full cadence, so healthy operation never trips it — a scheduled
// refresh lands well inside — and what it catches is a refresh loop that
// stopped. That is reachable rather than theoretical: refreshes are held off on
// a loaded machine and while a build is active, and CI runners are both.
const SNAPSHOT_SERVE_MAX_AGE: Duration = Duration::from_secs(2 * 30 * 60);
const SNAPSHOT_RETRY_INTERVAL: Duration = Duration::from_secs(60 * 60);
// Ceiling on a compressed snapshot's declared uncompressed size, so a torn or
// hostile length prefix cannot drive an unbounded allocation. Comfortably
// above the server's content budget (144 MiB); a legitimate body never
// approaches it.
const SNAPSHOT_DECOMPRESS_MAX_BYTES: usize = 512 << 20;
// A leader that finds itself alone lingers this long before firing, giving a
// near-simultaneous straggler time to join its batch. Once batches flow the
// followers accumulating during each round trip carry the coalescing, so this
// only pays out at the very start and end of a demand burst; kept far below a
// WAN round trip so a lone fetch is barely delayed.
const DEMAND_BATCH_LINGER: Duration = Duration::from_millis(3);
// Failed fetches retry much sooner than definitive not-found: the server
// answers UNAVAILABLE while it builds a large namespace's snapshot index,
// and timeouts/transport errors are transient by the same token.
const SNAPSHOT_ERROR_RETRY_INTERVAL: Duration = Duration::from_secs(60);
// How long a snapshot that advertised a blob the remote no longer holds stays
// out of service before its full refetch. Resolves go per key meanwhile, where
// the server's presence gate answers an entry with evicted blobs as a miss.
const SNAPSHOT_STALE_RETRY_INTERVAL: Duration = Duration::from_secs(60);
const SNAPSHOT_IDLE_EVICT: Duration = Duration::from_secs(60 * 60);
const SNAPSHOT_MAX_INSTANCES: usize = 8;

// How long after the last CAS operation the machine still counts as busy. A
// build's traffic arrives in bursts with gaps between them (a link step, a test
// run, the developer reading a diagnostic), so a short window would read those
// gaps as idle and start competing with the build it is meant to stay out of.
const BUSY_AFTER_LAST_OP: Duration = Duration::from_secs(90);
// One-minute load average per core above which the machine counts as busy. The
// one-minute figure is the shortest the kernel keeps, so it already lags a
// burst; staying under 1.0 keeps a core's worth of headroom for the developer.
const BUSY_LOAD_PER_CORE: f64 = 0.6;
// How often to say we are holding off. The tick is every 10s, so an unthrottled
// line would bury the log through a long build.
const BUSY_LOG_INTERVAL: Duration = Duration::from_secs(5 * 60);

/// Why a machine in this state is too busy for background snapshot work, or
/// None when it is free enough. `idle` is the time since the last CAS operation
/// (None when no path has served one yet). Pure so the policy is unit-testable.
fn busy_verdict(idle: Option<Duration>, load_per_core: Option<f64>) -> Option<String> {
    if let Some(idle) = idle {
        if idle < BUSY_AFTER_LAST_OP {
            return Some(format!("a build was active {}s ago", idle.as_secs()));
        }
    }
    match load_per_core {
        Some(load) if load > BUSY_LOAD_PER_CORE => Some(format!("load is {load:.2} per core")),
        _ => None,
    }
}

/// The one-minute load average per core, or None if the platform will not say.
fn load_per_core() -> Option<f64> {
    let mut averages = [0f64; 3];
    // SAFETY: getloadavg fills at most `nelem` entries of an array we own, and
    // returns how many it wrote (-1 if it cannot).
    let written = unsafe { libc::getloadavg(averages.as_mut_ptr(), 1) };
    if written < 1 {
        return None;
    }
    let cores = std::thread::available_parallelism().ok()?.get() as f64;
    Some(averages[0] / cores)
}

/// The snapshot delta cadence, honoring TUIST_CAS_SNAPSHOT_DELTA_INTERVAL
/// (seconds) and falling back to SNAPSHOT_DELTA_INTERVAL_DEFAULT_SECS.
fn snapshot_delta_interval() -> Duration {
    std::env::var("TUIST_CAS_SNAPSHOT_DELTA_INTERVAL")
        .ok()
        .and_then(|value| value.parse::<u64>().ok())
        .map(Duration::from_secs)
        .unwrap_or(Duration::from_secs(SNAPSHOT_DELTA_INTERVAL_DEFAULT_SECS))
}
// The bulk-warm budget, in value-graph nodes (each node is one blob fetch).
// Sized past the largest closure a single build replays (~37.5k on the CLI
// fixture) so a right-sized namespace still warms completely.
const PREMATERIALIZE_MAX_NODES: usize = 60_000;

/// The bulk-warm budget, overridable for the full-ingestion layer: `0` lifts
/// the cap entirely so the whole (trunk-scoped) snapshot is materialized into
/// the local CAS ahead of any build. Default keeps the shipped bound.
fn prematerialize_max_nodes() -> usize {
    std::env::var("TUIST_CAS_PREMATERIALIZE_NODES")
        .ok()
        .and_then(|value| value.parse().ok())
        .unwrap_or(PREMATERIALIZE_MAX_NODES)
}

/// Suffix of the file that carries a spool record's publish tags. Both this
/// proxy's `sweep` and the plugin's own `sweep_spool` walk the spool directory
/// and must skip it.
pub const TAGS_SUFFIX: &str = ".tags";

/// A record's identity: its path with the base name, which stays the same once
/// a sweeper has claimed the record as `<base>.claim-<pid>`.
fn record_identity(record_path: &str) -> std::path::PathBuf {
    let path = std::path::Path::new(record_path);
    let name = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or_default();
    let base = name.split_once(".claim-").map(|(b, _)| b).unwrap_or(name);
    path.with_file_name(base)
}

/// The sidecar path for a record, keyed off its identity so it is still found
/// once a sweeper has claimed the record.
fn tags_path(record_path: &str) -> std::path::PathBuf {
    let mut sidecar = record_identity(record_path).into_os_string();
    sidecar.push(TAGS_SUFFIX);
    std::path::PathBuf::from(sidecar)
}

/// How many records the ledger remembers. Past it, a record's decision is not
/// remembered and a later acceptance decides again.
const SPOOL_LEDGER_MAX: usize = 100_000;

/// A record still spooled this long after the build wrote it is dropped by the
/// periodic sweep. An hour-old record is a publication that failed every
/// retry of every sweep since, and holding it keeps its store
/// handle open (`reclaim_idle` spares a store that owes publications) and every
/// sweep reading it. Drains do not drop records: a promote gate reads an empty
/// spool as "everything landed", which a dropped record would fake.
const SPOOL_RECORD_MAX_AGE: Duration = Duration::from_secs(60 * 60);

/// Which records a sweep of the spool enqueues.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Sweep {
    /// The maintenance tick: drops records past `SPOOL_RECORD_MAX_AGE` and
    /// enqueues the rest.
    Periodic,
    /// The maintenance tick once the window of a credential refusal ran out:
    /// drops expired records like `Periodic`, then enqueues only the newest,
    /// whose publication probes the refusal. The newest is the record most
    /// likely to still have its value graph in the store, which it needs to
    /// reach the upload that probes.
    Probe,
    /// A drain: every record, now. Its caller has a deadline of its own.
    Everything,
}

/// What the first acceptance of a record decided.
#[derive(Clone, Debug, PartialEq, Eq)]
enum SpoolDecision {
    /// The project did not upload: the record is removed, not published.
    Rejected,
    /// The (branch, trunk) to publish it under.
    Tags(String, String),
}

/// The first decision about each record the proxy has accepted, until that
/// decision is on disk.
///
/// A request accepts a record without touching the spool, and the publisher or
/// the spool cleaner acts on it later. Until then, a sweep or a re-sent notice
/// can accept the same record again under a policy or a branch that has moved,
/// and must not contradict the first acceptance. A rejection is remembered
/// until the cleaner has tried to remove the record, and tags until the
/// publisher has bound them to the record's sidecar, which is the durable copy.
#[derive(Default)]
struct SpoolLedger {
    decisions: Mutex<HashMap<PathBuf, SpoolDecision>>,
    // Records whose sidecar is being bound, so each is bound by one publisher
    // thread at a time.
    binding: Mutex<HashSet<PathBuf>>,
    bound: Condvar,
}

/// One publisher thread's turn to bind a record's sidecar.
struct BindingTurn<'a> {
    ledger: &'a SpoolLedger,
    identity: PathBuf,
}

impl Drop for BindingTurn<'_> {
    fn drop(&mut self) {
        self.ledger
            .binding
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&self.identity);
        self.ledger.bound.notify_all();
    }
}

impl SpoolLedger {
    /// The record's first decision, recording `decided` if there is none.
    fn accept(&self, identity: PathBuf, decided: SpoolDecision) -> SpoolDecision {
        let mut decisions = self.decisions.lock().unwrap();
        if let Some(first) = decisions.get(&identity) {
            return first.clone();
        }
        if decisions.len() < SPOOL_LEDGER_MAX {
            decisions.insert(identity, decided.clone());
        }
        decided
    }

    /// Forgets the record's decision if it is `Rejected`, or if it is tags.
    fn settle(&self, identity: &Path, rejected: bool) {
        let mut decisions = self.decisions.lock().unwrap();
        if decisions
            .get(identity)
            .is_some_and(|decision| (*decision == SpoolDecision::Rejected) == rejected)
        {
            decisions.remove(identity);
        }
    }

    fn turn_to_bind(&self, identity: PathBuf) -> BindingTurn<'_> {
        let mut binding = self.binding.lock().unwrap();
        while binding.contains(&identity) {
            binding = self.bound.wait(binding).unwrap();
        }
        binding.insert(identity.clone());
        BindingTurn {
            ledger: self,
            identity,
        }
    }
}

/// `branch\ntrunk`, where an empty field encodes `None`. Neither resolver can
/// yield an empty branch name, so the round trip is lossless: the same encoding
/// the publish queue item uses.
fn encode_tags(branch: &str, trunk: &str) -> Vec<u8> {
    format!("{branch}\n{trunk}").into_bytes()
}

fn decode_tags(bytes: &[u8]) -> Option<(String, String)> {
    let contents = std::str::from_utf8(bytes).ok()?;
    let (branch, trunk) = contents.split_once('\n')?;
    Some((branch.to_string(), trunk.to_string()))
}

/// The plugin's write-ahead publication spool for a CAS path. One place, so the
/// sweep, the drain accounting and the plugin agree on the name.
fn spool_dir(cas_path: &str) -> std::path::PathBuf {
    std::path::Path::new(cas_path).join("tuist-spool")
}

/// How many publication records are still spooled under `cas_path`: what this
/// machine recorded and has NOT got onto the remote. A record is deleted only
/// once its publication succeeded (or the policy dropped it), so zero here is
/// the proof a drain waits for.
///
/// Counts exactly what `sweep_path` would try to publish — sidecars are not
/// records, a claimed record still is — so the two cannot disagree about what
/// is owed.
fn spool_records(cas_path: &str) -> usize {
    let Ok(entries) = std::fs::read_dir(spool_dir(cas_path)) else {
        return 0;
    };
    entries
        .flatten()
        .filter(|entry| {
            entry
                .file_name()
                .to_str()
                .is_some_and(|name| !name.ends_with(TAGS_SUFFIX))
        })
        .count()
}

/// Unlike drain accounting, an unreadable spool cannot authorize an upgrade.
fn spool_is_empty(cas_path: &str) -> bool {
    match std::fs::read_dir(spool_dir(cas_path)) {
        Ok(mut entries) => entries.all(|entry| {
            entry.ok().is_some_and(|entry| {
                entry.file_name().to_str().is_some_and(|name| name.ends_with(TAGS_SUFFIX))
            })
        }),
        Err(error) => error.kind() == std::io::ErrorKind::NotFound,
    }
}

/// How long a drain waits when its caller names no budget of its own.
const DRAIN_TIMEOUT_DEFAULT: Duration = Duration::from_secs(120);
/// Ceiling on a caller-named budget. A drain parks a proxy thread and the
/// request comes from outside this process, so the number is not the caller's
/// to make unbounded.
const DRAIN_TIMEOUT_MAX: Duration = Duration::from_secs(600);
/// Pause between drain attempts. A publication that failed keeps its record and
/// the periodic sweeper is 10s away, which is most of a caller's budget.
const DRAIN_RETRY_BACKOFF: Duration = Duration::from_secs(2);
/// How long past its budget a drain may run before it is answered as unable to
/// finish. A drain that is not stuck returns within one pause of its deadline,
/// and the client reads for 30s past it (`proxy_proto::DRAIN_READ_GRACE`).
const DRAIN_ANSWER_GRACE: Duration = Duration::from_secs(5);
/// How long a prune may run before it is answered as unable to finish, inside
/// the 300s the client reads for (`proxy_proto::PRUNE_READ_TIMEOUT`).
const PRUNE_ANSWER_WITHIN: Duration = Duration::from_secs(240);

/// The caller's wait budget, as `u32` big-endian milliseconds. Absent or zero
/// reads as the default, anything above the ceiling is clamped.
fn drain_timeout(payload: &[u8]) -> Duration {
    let Ok(bytes) = <[u8; 4]>::try_from(payload) else {
        return DRAIN_TIMEOUT_DEFAULT;
    };
    match u32::from_be_bytes(bytes) {
        0 => DRAIN_TIMEOUT_DEFAULT,
        millis => Duration::from_millis(u64::from(millis)).min(DRAIN_TIMEOUT_MAX),
    }
}

/// How long a build waits for one upload when its caller names no budget.
const UPLOAD_WAIT_DEFAULT: Duration = Duration::from_secs(30);
/// Ceiling on a caller-named upload wait, for the same reason as
/// `DRAIN_TIMEOUT_MAX`.
const UPLOAD_WAIT_MAX: Duration = Duration::from_secs(120);
/// Failed uploads in a row after which builds stop waiting. One failure is as
/// likely to be the record as the remote; a run of them is the remote.
const UPLOAD_WAIT_FAILURES_TO_OPEN: u64 = 3;
/// How long builds stop waiting once uploads fail or stall. Afterwards a single
/// upload waits again, and only its success lets the rest wait.
const UPLOAD_WAIT_OPEN_MS: u64 = 60_000;
/// How often a waiting build checks whether the breaker has released it.
const UPLOAD_WAIT_POLL: Duration = Duration::from_millis(25);

fn upload_wait_budget(millis: u32) -> Duration {
    match millis {
        0 => UPLOAD_WAIT_DEFAULT,
        millis => Duration::from_millis(u64::from(millis)).min(UPLOAD_WAIT_MAX),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum UploadWaitAdmission {
    Closed,
    Probe,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum UploadWaitOutcome {
    Published,
    Failed,
    TimedOut,
    // The breaker opened while this build waited. Says nothing about this
    // upload, so it is not recorded.
    Released,
    // The remote already held the value, so nothing was waited for. Says
    // nothing about uploads either.
    AlreadyPublished,
}

/// Decides whether a build waits for its upload.
///
/// A build waits once per cache put, and every compile puts. So a remote that
/// stalls or refuses uploads would cost a wait per compile: a thousand compiles
/// at a 30s budget is a build that never finishes. Once uploads stall, or fail
/// several times in a row, builds stop waiting for `UPLOAD_WAIT_OPEN_MS`,
/// including the ones already waiting, and their records are published in the
/// background instead. After the window a single upload waits again, and only
/// its success lets every build wait.
#[derive(Default)]
struct UploadWaitBreaker {
    // Epoch ms until which builds do not wait; 0 while builds wait.
    open_until_ms: AtomicU64,
    probing: AtomicBool,
    consecutive_failures: AtomicU64,
}

impl UploadWaitBreaker {
    fn admit(&self, now_ms: u64) -> Option<UploadWaitAdmission> {
        let open_until = self.open_until_ms.load(Ordering::Acquire);
        if open_until == 0 {
            return Some(UploadWaitAdmission::Closed);
        }
        if now_ms < open_until {
            return None;
        }
        self.probing
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .ok()
            .map(|_| UploadWaitAdmission::Probe)
    }

    /// Whether builds waiting since before a stall should stop: the breaker
    /// opened after they were let in. A probe is let in while it is open, so
    /// only a build let in while it was closed is released.
    fn releases(&self, admission: UploadWaitAdmission) -> bool {
        admission == UploadWaitAdmission::Closed && self.open_until_ms.load(Ordering::Acquire) != 0
    }

    /// Gives back an admission whose build had nothing to wait for, so a probe
    /// it held goes to the next build.
    fn forgo(&self, admission: UploadWaitAdmission) {
        if admission == UploadWaitAdmission::Probe {
            self.probing.store(false, Ordering::Release);
        }
    }

    fn record(&self, admission: UploadWaitAdmission, outcome: UploadWaitOutcome, now_ms: u64) {
        if outcome == UploadWaitOutcome::AlreadyPublished {
            self.forgo(admission);
            return;
        }
        if outcome == UploadWaitOutcome::Released {
            return;
        }
        let probe = admission == UploadWaitAdmission::Probe;
        if outcome == UploadWaitOutcome::Published {
            self.consecutive_failures.store(0, Ordering::Release);
            if probe {
                self.open_until_ms.store(0, Ordering::Release);
                self.probing.store(false, Ordering::Release);
                crate::log_line("upload wait: uploads succeed again; builds wait for them");
            }
            return;
        }
        let failures = self.consecutive_failures.fetch_add(1, Ordering::AcqRel) + 1;
        if probe || outcome == UploadWaitOutcome::TimedOut || failures >= UPLOAD_WAIT_FAILURES_TO_OPEN
        {
            let previous = self
                .open_until_ms
                .swap(now_ms + UPLOAD_WAIT_OPEN_MS, Ordering::AcqRel);
            if previous == 0 {
                crate::log_line(&format!(
                    "upload wait: uploads are {}; builds stop waiting for them for {}s and they are published in the background",
                    if outcome == UploadWaitOutcome::TimedOut { "stalling" } else { "failing" },
                    UPLOAD_WAIT_OPEN_MS / 1000
                ));
            }
        }
        if probe {
            self.probing.store(false, Ordering::Release);
        }
    }
}

/// The per-generation byte limit a PRUNE request carries. A malformed or zero
/// payload means "no budget to impose": prune against whatever limit the store
/// already has rather than refuse, since a caller that only wants the
/// generations collected has nothing useful to send.
fn prune_limit(payload: &[u8]) -> u64 {
    <[u8; 8]>::try_from(payload).map_or(0, u64::from_be_bytes)
}

/// Deletes a spool record and the tags written beside it. A leaked sidecar
/// would be read back by whatever record later reuses that name.
fn remove_record(record_path: &str) {
    let _ = std::fs::remove_file(record_path);
    let _ = std::fs::remove_file(tags_path(record_path));
}

/// Whether a spooled record is older than `SPOOL_RECORD_MAX_AGE`, by the file's
/// modification time, which the claim rename keeps. A record whose time cannot
/// be read is not expired: dropping is the exception, not the default.
fn record_expired(modified: Option<std::time::SystemTime>, now: std::time::SystemTime) -> bool {
    modified
        .and_then(|modified| now.duration_since(modified).ok())
        .is_some_and(|age| age > SPOOL_RECORD_MAX_AGE)
}

/// The store directory a spool record belongs to: `<cas_path>/tuist-spool/<record>`.
fn spool_owner(record_path: &str) -> String {
    let record = Path::new(record_path);
    record
        .parent()
        .and_then(Path::parent)
        .unwrap_or(record)
        .to_string_lossy()
        .into_owned()
}

/// Whether the record names the value this proxy last published for its key,
/// so the remote already holds it. A trunk build may still republish it to claim
/// the entry for trunk (see `is_redundant_reput`), but that moves a tag, not
/// bytes, so a build has nothing to wait for.
fn value_already_published(state: &PathState, record_path: &str) -> bool {
    let Ok(bytes) = std::fs::read(record_path) else {
        return false;
    };
    let Some(record) = PublishRecord::decode_body(&bytes, None) else {
        return false;
    };
    matches!(
        state.resolved.lock().unwrap().get(&record.key),
        Some(Resolution::Hit(value)) if value == &record.value_digest
    )
}

/// What the `cas-upload-wait` thread reports to the build waiting on it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum WaitedPublication {
    /// The remote already held the value; the record went to the pool.
    AlreadyPublished,
    /// The record was published and is gone from the spool.
    Published,
    /// The publication failed, or left its record behind.
    Failed,
}

/// Waits for the `cas-upload-wait` thread's report until `deadline` passes or
/// `released` says the build should stop waiting. That thread reports once the
/// record has been published by it or by the pool worker that already had it.
fn await_publication(
    report: &std::sync::mpsc::Receiver<WaitedPublication>,
    deadline: Instant,
    released: impl Fn() -> bool,
) -> UploadWaitOutcome {
    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        match report.recv_timeout(UPLOAD_WAIT_POLL.min(remaining)) {
            Ok(WaitedPublication::Published) => return UploadWaitOutcome::Published,
            Ok(WaitedPublication::AlreadyPublished) => return UploadWaitOutcome::AlreadyPublished,
            Ok(WaitedPublication::Failed) | Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => {
                return UploadWaitOutcome::Failed;
            }
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {}
        }
        if released() {
            return UploadWaitOutcome::Released;
        }
        if deadline <= Instant::now() {
            return UploadWaitOutcome::TimedOut;
        }
    }
}

/// Whether a re-put can be dropped without a `publish` round trip. True only
/// when its value matches one we already resolved AND it is not a trunk publish:
/// a trunk publish is the reclaim path and must reach `publish` even on a value
/// match, because the entry it matches may still carry a feature-branch tag that
/// only republishing under the trunk tag can claim into the trunk view. A trunk
/// publish is one that names a branch equal to the trunk it targets.
fn is_redundant_reput(branch: Option<&str>, trunk: Option<&str>, value_matches: bool) -> bool {
    let reclaims_into_trunk = branch.is_some() && branch == trunk;
    value_matches && !reclaims_into_trunk
}

/// How much of a trunk snapshot to pull before a build asks for it. The two
/// layers cost different orders of magnitude and are worth disabling
/// separately, so one setting names all three states rather than leaving the
/// middle one to be spelled with a node budget.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum PrefetchMode {
    /// Nothing proactive: no snapshot, no warm. Every resolve is a per-key
    /// round trip and every object arrives on demand.
    Off,
    /// The snapshot only: one round trip for the trunk's keys, no bytes pulled
    /// ahead of the build that needs them. What CI wants: keys are orders of
    /// magnitude lighter than bytes, and a machine whose proxy and build start
    /// together has no window to warm in, so the byte layer would race the build
    /// it is meant to help.
    Keys,
    /// The snapshot and its whole byte closure, materialized ahead of the build.
    ///
    /// The default, because it is affordable and it pays: the trunk scoping
    /// bounds the warm to the project's closure instead of a whole shared
    /// namespace, it runs off any build's critical path, it is idempotent
    /// (objects already on disk are skipped, so steady state only fetches the
    /// delta a new snapshot introduced), and Xcode's size-LRU bounds the store
    /// it lands in. Measured on a mastodon-sized project: ~12s of off-path
    /// fetching turns a from-scratch trunk build from ~57s into ~33s at 50ms
    /// RTT, cutting demand stalls ~14x.
    Full,
}

/// Pure so the policy is testable without writing to the process environment.
/// An unrecognized value reads as `Full`, matching how the other flags treat
/// anything that is not an explicit opt-out: a typo must not silently turn
/// caching down.
fn prefetch_mode_from(value: Option<&str>) -> PrefetchMode {
    match value.map(str::trim).map(str::to_ascii_lowercase).as_deref() {
        Some("0" | "off" | "false" | "no" | "none") => PrefetchMode::Off,
        Some("keys") => PrefetchMode::Keys,
        _ => PrefetchMode::Full,
    }
}

fn prefetch_mode() -> PrefetchMode {
    prefetch_mode_from(std::env::var("TUIST_CAS_PREFETCH").ok().as_deref())
}
// View refresh: per-key hits taken while a snapshot was Ready get their
// manifests re-published in the background (see Proxy.view_refresh). The
// per-tick batch keeps a full cold build's backlog (~10k keys) draining in
// well under an hour without contending with the build's own traffic; the
// queue cap bounds memory if the server never accepts them.
const VIEW_REFRESH_PER_TICK: usize = 100;
/// How many refreshes a proxy remembers having done, to suppress duplicates.
/// Deliberately its own bound: the queue's cap protects memory against a server
/// that never accepts, while this one is a history whose entries are never
/// retired, so reusing that number turned "the queue is full" into "this machine
/// is finished refreshing". Full means forget, never refuse.
const VIEW_REFRESH_HISTORY_MAX: usize = 200_000;
const VIEW_REFRESH_MAX_QUEUE: usize = 50_000;

/// How long a cached miss is served before it is re-resolved. Positive results
/// are content-addressed and kept forever; only negatives expire, so a key
/// published by another machine after our miss becomes visible on the next
/// resolve past this window rather than requiring a proxy restart.
const NEGATIVE_TTL: Duration = Duration::from_secs(60);
// A publication skipped because the remote refused the credential. Reported once
// by the remote that refused it, not once per spooled record.
const CREDENTIAL_REFUSED: &str = "remote refused the cache credential";

/// How long a path may go without a request before its in-memory caches are
/// reclaimed and its store's handle released by the maintenance loop. Well
/// beyond a build's internal pauses (planning gaps, incremental rebuilds), so an
/// actively-built project is never reclaimed mid-work; a reclaimed path reopens
/// its store and re-warms from the remote on its next build. Bounds the RAM,
/// and the leaf mappings, a long-lived proxy holds for projects nobody is
/// building, which the size caps alone never release.
const IDLE_RECLAIM: Duration = Duration::from_secs(30 * 60);

/// How long a registered path may go without a build using it before the
/// registry forgets it. A forgotten path is registered again by the next build
/// that declares its instance.
const REGISTRY_FORGET_AFTER: Duration = Duration::from_secs(3 * 24 * 60 * 60);

/// How far a path's last use may move past the one on disk before it is written.
const PATH_USE_RECORD_INTERVAL: Duration = Duration::from_secs(60 * 60);

/// How long a path whose store failed to reopen answers misses before the next
/// check starts another attempt.
const REOPEN_RETRY_INTERVAL: Duration = Duration::from_secs(5);

/// How long after a store open starts a resolve on its path waits for it to
/// finish. A healthy open takes milliseconds, and the requests that arrive
/// inside one are a build's first lookups; past this, they answer misses.
const OPEN_WAIT: Duration = Duration::from_secs(1);

/// How long a store open, prune or release, or a file operation inside a CAS
/// directory, may run before the proxy reports that it has not returned. A
/// healthy one takes milliseconds.
const STORE_STALL_REPORT: Duration = Duration::from_secs(10);

/// How often the proxy looks for store work past `STORE_STALL_REPORT`.
pub const STORE_STALL_CHECK_INTERVAL: Duration = Duration::from_secs(1);

/// Store work that can block in the kernel and cannot be cancelled: opening,
/// pruning and releasing a store, and the proxy's reads and writes of files in
/// its spool. Nothing a client waits on runs it, and work still running after
/// the report threshold is logged once (`take_stalls`) and named in the answer
/// to lookups on its path (`stalled_on`).
struct StoreStalls {
    next_id: AtomicU64,
    running: Mutex<Vec<StoreWork>>,
    report_after_ms: AtomicU64,
}

struct StoreWork {
    id: u64,
    cas_path: String,
    what: &'static str,
    started: Instant,
    reported: bool,
}

/// Ends the tracking of one piece of store work when it returns, including by
/// unwinding.
struct StoreWorkGuard<'a> {
    stalls: &'a StoreStalls,
    id: u64,
}

impl Drop for StoreWorkGuard<'_> {
    fn drop(&mut self) {
        let mut running = self
            .stalls
            .running
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let Some(at) = running.iter().position(|work| work.id == self.id) else {
            return;
        };
        let work = running.swap_remove(at);
        drop(running);
        if work.reported {
            crate::log_line(&format!(
                "{} at {} returned after {}s",
                work.what,
                work.cas_path,
                work.started.elapsed().as_secs()
            ));
        }
    }
}

impl StoreStalls {
    fn new() -> Self {
        Self {
            next_id: AtomicU64::new(0),
            running: Mutex::new(Vec::new()),
            report_after_ms: AtomicU64::new(STORE_STALL_REPORT.as_millis() as u64),
        }
    }

    fn report_after(&self) -> Duration {
        Duration::from_millis(self.report_after_ms.load(Ordering::Relaxed))
    }

    fn begin(&self, cas_path: &str, what: &'static str) -> StoreWorkGuard<'_> {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        self.running.lock().unwrap().push(StoreWork {
            id,
            cas_path: cas_path.to_string(),
            what,
            started: Instant::now(),
            reported: false,
        });
        StoreWorkGuard { stalls: self, id }
    }

    /// Runs `work`, tracked as `what` on the store at `cas_path`.
    fn watch<T>(&self, cas_path: &str, what: &'static str, work: impl FnOnce() -> T) -> T {
        let _tracked = self.begin(cas_path, what);
        work()
    }

    /// The work past the threshold at `now` that has not been reported yet,
    /// which is now marked reported: `(cas_path, what, running for)`.
    fn take_stalls(&self, now: Instant) -> Vec<(String, &'static str, Duration)> {
        let threshold = self.report_after();
        let mut running = self.running.lock().unwrap();
        running
            .iter_mut()
            .filter(|work| !work.reported && now.saturating_duration_since(work.started) >= threshold)
            .map(|work| {
                work.reported = true;
                (
                    work.cas_path.clone(),
                    work.what,
                    now.saturating_duration_since(work.started),
                )
            })
            .collect()
    }

    /// The longest-running work on the store at `cas_path` that is past the
    /// threshold at `now`.
    fn stalled_on(&self, cas_path: &str, now: Instant) -> Option<(&'static str, Duration)> {
        let threshold = self.report_after();
        self.running
            .lock()
            .unwrap()
            .iter()
            .filter(|work| work.cas_path == cas_path)
            .map(|work| (work.what, now.saturating_duration_since(work.started)))
            .filter(|(_, running_for)| *running_for >= threshold)
            .max_by_key(|(_, running_for)| *running_for)
    }
}

/// What the proxy logs, and answers lookups on the path with, about store work
/// that has not returned.
fn store_stall_message(cas_path: &str, what: &str, running_for: Duration) -> String {
    format!(
        "{STORE_STALL_ERROR}: {what} at {cas_path} has not returned after {}s. macOS privacy \
         permissions (Full Disk Access, or Files and Folders) or endpoint-security software can \
         hold file access for tuist-cas-proxy",
        running_for.as_secs()
    )
}

/// How many connections the proxy handles at once. A request is one connection
/// and a client thread holds one at a time (see `proxy_proto`), so a build has
/// about as many open as it has threads asking: swift-build's task lanes and
/// each compiler's demand loads, a few per core, plus one PUBLISH_WAIT per
/// compile for as long as its upload takes. That peaks around a hundred on the
/// largest Macs. Past this limit handlers are not finishing, and more threads
/// would only join them.
const MAX_CONCURRENT_REQUESTS: usize = 256;

/// DRAINs and PRUNEs admitted past `MAX_CONCURRENT_REQUESTS`. A runner's
/// teardown sends one of each after its build ends, never many, and refusing
/// them turns an answer the proxy may still be able to give into "could not
/// ask".
const MAX_CONCURRENT_CONTROL_REQUESTS: usize = 8;

/// How long the accept loop reads a refused connection's request before closing
/// it. A client writes its request as soon as it connects.
const REFUSED_REQUEST_READ_TIMEOUT: Duration = Duration::from_millis(100);

/// Counts the connections being handled against a limit.
struct RequestLimit {
    limit: AtomicUsize,
    in_flight: AtomicUsize,
    control_in_flight: AtomicUsize,
    // Set while connections are being refused, so saturation is logged once
    // per episode rather than per connection.
    saturated: AtomicBool,
    refused: AtomicU64,
}

/// One admitted connection. Dropping it frees the place.
struct RequestSlot<'a> {
    in_flight: &'a AtomicUsize,
}

impl Drop for RequestSlot<'_> {
    fn drop(&mut self) {
        self.in_flight.fetch_sub(1, Ordering::AcqRel);
    }
}

impl RequestLimit {
    fn new(limit: usize) -> Self {
        Self {
            limit: AtomicUsize::new(limit),
            in_flight: AtomicUsize::new(0),
            control_in_flight: AtomicUsize::new(0),
            saturated: AtomicBool::new(false),
            refused: AtomicU64::new(0),
        }
    }

    fn admit(counter: &AtomicUsize, limit: usize) -> Option<RequestSlot<'_>> {
        counter
            .fetch_update(Ordering::AcqRel, Ordering::Acquire, |current| {
                (current < limit).then_some(current + 1)
            })
            .ok()
            .map(|_| RequestSlot { in_flight: counter })
    }

    fn acquire(&self) -> Option<RequestSlot<'_>> {
        let limit = self.limit.load(Ordering::Relaxed);
        let slot = Self::admit(&self.in_flight, limit)?;
        // An episode ends once a quarter of the places are free, so a proxy
        // hovering at the limit does not log every connection.
        let recovered = self.in_flight.load(Ordering::Acquire) <= limit - limit / 4;
        if recovered && self.saturated.swap(false, Ordering::AcqRel) {
            crate::log_line(&format!(
                "proxy accepting requests again after refusing {}",
                self.refused.swap(0, Ordering::AcqRel)
            ));
        }
        Some(slot)
    }

    fn acquire_control(&self) -> Option<RequestSlot<'_>> {
        Self::admit(&self.control_in_flight, MAX_CONCURRENT_CONTROL_REQUESTS)
    }

    /// Counts a refused connection, logging the first of an episode and why.
    fn note_refused(&self, reason: &str) {
        self.refused.fetch_add(1, Ordering::AcqRel);
        if !self.saturated.swap(true, Ordering::AcqRel) {
            crate::log_line(&format!(
                "proxy saturated ({reason}): {} requests in flight (limit {}); refusing new ones, \
                 which answer as local cache misses, until handlers finish",
                self.in_flight.load(Ordering::Acquire),
                self.limit.load(Ordering::Relaxed)
            ));
        }
    }
}

/// Runs `work` on a thread named `name` and returns its result if it finishes
/// within `budget`. Work that runs longer keeps running and its result is
/// dropped. `None` also when the thread could not start.
fn finish_within<T: Send + 'static>(
    name: &str,
    budget: Duration,
    work: impl FnOnce() -> T + Send + 'static,
) -> Option<T> {
    let (sender, receiver) = std::sync::mpsc::channel();
    std::thread::Builder::new()
        .name(name.into())
        .spawn(move || {
            let _ = sender.send(work());
        })
        .ok()?;
    receiver.recv_timeout(budget).ok()
}

/// How often `bound_store` measures a store whose project set a size limit.
/// Measuring walks the store directory, and a prune that could not rotate the
/// store (another process still holds it open) would otherwise be retried on
/// every tick.
const STORE_BOUND_INTERVAL: Duration = Duration::from_secs(10 * 60);

/// The per-generation limit for a store whose footprint may reach
/// `store_size_limit` bytes. A pruned store settles at about twice its
/// per-generation limit (the primary plus the upstream it demoted), so halving
/// is what keeps the footprint within what the project asked for. Never 0,
/// which `prune_store` reads as imposing no limit.
///
/// A Tuist runner does NOT halve the figure it stages for its compilation cache,
/// and the difference is the reserve. A runner's cache image keeps room a job
/// grows into, and its stores are pruned only at the two ends of a job, so they
/// are budgeted to reach their whole figure and overshoot it in between. A
/// machine running this proxy has no such reserve and is pruned on a timer, so
/// here the project's limit is a footprint the store stays within.
fn generation_limit(store_size_limit: u64) -> u64 {
    (store_size_limit / 2).max(1)
}

/// `generation_sizes` keyed by each generation's `N` in `v1.N`.
fn indexed_generation_sizes(sizes: &HashMap<String, u64>) -> BTreeMap<u64, u64> {
    sizes
        .iter()
        .filter_map(|(name, size)| Some((name.strip_prefix("v1.")?.parse().ok()?, *size)))
        .collect()
}

/// The size limit of a store several projects share: the smallest any of them
/// set. A project that set none does not lift the others'. Pure so the policy
/// is unit-testable.
fn shared_store_limit(limits: impl IntoIterator<Item = Option<u64>>) -> Option<u64> {
    limits.into_iter().flatten().min()
}

/// A cached resolve outcome for a key.
enum Resolution {
    /// Lookup metadata cannot suppress a replacement upload after a failed
    /// restore. Its bytes must still be prepared before a compiler hit.
    Candidate(Vec<u8>),
    /// A completed publication, which can suppress a duplicate spool record.
    Hit(Vec<u8>),
    /// A miss, with the time it was cached so it can expire (see NEGATIVE_TTL).
    Miss(Instant),
}

/// The pre-single-flight cache decision for a key (see `fast_path`).
enum FastPath {
    /// Serve this value digest: a cached Hit whose value object is still on disk.
    Hit(Vec<u8>),
    /// Serve a fresh negative: a cached Miss still inside NEGATIVE_TTL.
    Miss,
    /// Fall through to a full (re-)resolve under single-flight.
    Resolve,
}

/// Decides what to serve for `key` from the resolved map before entering
/// single-flight. A cached Hit is served ONLY when `present` confirms its value
/// object is still on disk; a Hit whose object is gone (the local CAS was wiped
/// by `xcodebuild clean` or a deleted DerivedData under this long-lived proxy)
/// calls `invalidate` and returns `Resolve`, so the graph is re-materialized
/// instead of handing the compiler a value whose blobs no longer exist (which
/// surfaces as `CAS error: missing object` in the frontend). Kept free of the
/// FFI presence load and of `PathState` so the guard is unit-testable: the map
/// is snapshotted and its lock released before `present` runs, both so the load
/// never serializes other keys and so a Hit can be probed off-lock.
/// Which of `owed` needs its bytes batch-read: not already on disk, and named by
/// an instruction that carries a blob digest rather than inlined bytes.
///
/// Everything it declines is declined for a reason the caller must not undo. A
/// node already on disk needs nothing. A node whose instruction is inlined has
/// its bytes already. A node with no instruction here is either a nested
/// withheld root or a snapshot-only node, and both belong to the per-child path,
/// which can recurse and can wait on a snapshot; this one may do neither.
///
/// Pure, so the selection can be tested without a store or a remote.
fn owed_needing_fetch(
    owed: &[Vec<u8>],
    present: impl Fn(&[u8]) -> bool,
    instruction: impl Fn(&[u8]) -> Option<(reapi::Digest, bool)>,
) -> Vec<(Vec<u8>, reapi::Digest)> {
    let mut wanted = Vec::new();
    for child in owed {
        if present(child) {
            continue;
        }
        // An inlined instruction names a blob too, so the flag is what decides,
        // never the presence of a digest.
        if let Some((blob, inlined)) = instruction(child) {
            if !inlined {
                wanted.push((child.clone(), blob));
            }
        }
    }
    wanted
}

fn fast_path(
    resolved: &Mutex<HashMap<Vec<u8>, Resolution>>,
    key: &[u8],
    present: impl FnOnce(&[u8]) -> bool,
    invalidate: impl FnOnce(),
) -> FastPath {
    let value = {
        let map = resolved.lock().unwrap();
        match map.get(key) {
            Some(Resolution::Hit(value) | Resolution::Candidate(value)) => value.clone(),
            Some(Resolution::Miss(at)) if at.elapsed() < NEGATIVE_TTL => return FastPath::Miss,
            _ => return FastPath::Resolve,
        }
    };
    if present(&value) {
        FastPath::Hit(value)
    } else {
        invalidate();
        FastPath::Resolve
    }
}

/// Whether a path's in-memory caches should be reclaimed: its on-disk CAS is
/// gone (deleted project/worktree — it never comes back) or it has been idle
/// past IDLE_RECLAIM. Pure so the policy is unit-testable.
fn should_reclaim(idle: Duration, cas_dir_gone: bool) -> bool {
    cas_dir_gone || idle > IDLE_RECLAIM
}

/// Whether the registry should forget a path: its store directory is gone, or no
/// build has used it for REGISTRY_FORGET_AFTER.
fn should_forget(unused_for: Duration, cas_dir_gone: bool) -> bool {
    cas_dir_gone || unused_for > REGISTRY_FORGET_AFTER
}

/// Only a path the filesystem reports as missing counts as gone, so a volume
/// that errors for another reason keeps its registration.
fn cas_dir_missing(cas_path: &str) -> bool {
    matches!(
        std::fs::symlink_metadata(cas_path),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound
    )
}

/// When a build last used a registered path, and the use the registry on disk
/// records for it, in seconds since the Unix epoch. `revision` changes on every
/// use, including two within one second.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct PathUse {
    at: u64,
    recorded: u64,
    revision: u64,
}

impl PathUse {
    fn needs_recording(&self) -> bool {
        self.at >= self.recorded.saturating_add(PATH_USE_RECORD_INTERVAL.as_secs())
    }
}

fn unix_seconds() -> u64 {
    std::time::SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|elapsed| elapsed.as_secs())
        .unwrap_or(0)
}

/// A cheap identity for the on-disk CAS directory. When it changes, the
/// directory was deleted and recreated (`xcodebuild clean` / a deleted
/// DerivedData) under this long-lived proxy, so the in-memory `known_local` and
/// `resolved` marks now describe a store that no longer exists on disk.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
struct CasGeneration {
    ino: u64,
    // Birth time in nanos since the Unix epoch; 0 when the platform can't report
    // it. Guards the (very unlikely) inode reuse when a directory is recreated.
    birth_nanos: u128,
    // Hash of the library the last build recorded for the store (see
    // `upstream::record_library`). Another Xcode's keeps its own files in the
    // same directory, so to the proxy a new library is a new store.
    library: u64,
}

/// The CAS directory's current generation, or `None` if it does not exist
/// (deleted and not yet recreated).
fn cas_generation(cas_path: &str) -> Option<CasGeneration> {
    let meta = std::fs::metadata(cas_path).ok()?;
    let birth_nanos = meta
        .created()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let mut library = std::hash::DefaultHasher::new();
    std::hash::Hash::hash(&crate::upstream::recorded_library(Path::new(cas_path)), &mut library);
    Some(CasGeneration {
        ino: meta.ino(),
        birth_nanos,
        library: std::hash::Hasher::finish(&library),
    })
}

/// Whether the CAS directory changed identity between two observations, i.e. it
/// was recreated (a wipe) or another Xcode started building in it. A `None`
/// current generation (the directory is gone) is not a change: a resolve can't
/// run against a missing store anyway, and `reclaim_idle` drops such a path's
/// marks; a `None` stored generation is the first observation. Pure so the wipe policy is unit-testable.
fn generation_changed(stored: Option<CasGeneration>, current: Option<CasGeneration>) -> bool {
    matches!((stored, current), (Some(prev), Some(now)) if prev != now)
}

/// What `check_generation` knows about a path's handle.
struct StoreBinding {
    /// Identity of the CAS directory the handle was last bound to. A change
    /// means the store was deleted and recreated under this long-lived proxy.
    generation: Option<CasGeneration>,
    reopen: Reopen,
    /// When the running open or rebind started, if one is running.
    open_started: Option<Instant>,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Reopen {
    /// Nothing is rebinding the handle.
    Idle,
    /// A `cas-reopen` thread is opening or rebinding the handle, or a prune or
    /// release owns it.
    InFlight,
    /// The last open failed at `at` and left the slot empty.
    Failed { at: Instant },
    /// No handle is held: none has been opened since the path was registered,
    /// or the proxy disposed it because the store went idle, its directory went
    /// away, or the registry forgot it (see `PathState::start_release`). The
    /// next use opens it, unless its directory is gone.
    Released,
}

/// What `check_generation` does for a path.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum StoreVerdict {
    /// Answer from the handle.
    Serve,
    /// Answer a miss: a reopen or prune is running, or a reopen failed inside
    /// `REOPEN_RETRY_INTERVAL`.
    Unavailable,
    /// Rebind the handle to the directory with this identity.
    Reopen(CasGeneration),
}

/// The verdict for a path from its binding and the CAS directory's identity at
/// `now`. A failed reopen is retried once the interval has passed whether or not
/// the directory changed again, because the slot it left is empty, and a
/// released store is reopened on its first use. Neither is reopened while its
/// directory is gone, because opening a store creates its directory. A live
/// handle on a directory that is gone is left to `reclaim_idle`, as in
/// `generation_changed`. Pure so the policy is unit-testable.
fn store_verdict(
    binding: &StoreBinding,
    current: Option<CasGeneration>,
    now: Instant,
) -> StoreVerdict {
    match (binding.reopen, current) {
        (Reopen::InFlight, _) => StoreVerdict::Unavailable,
        (Reopen::Released, Some(current)) => StoreVerdict::Reopen(current),
        (Reopen::Released, None) => StoreVerdict::Unavailable,
        (Reopen::Failed { at }, Some(current))
            if now.saturating_duration_since(at) >= REOPEN_RETRY_INTERVAL =>
        {
            StoreVerdict::Reopen(current)
        }
        (Reopen::Failed { .. }, _) => StoreVerdict::Unavailable,
        (Reopen::Idle, Some(current))
            if generation_changed(binding.generation, Some(current)) =>
        {
            StoreVerdict::Reopen(current)
        }
        (Reopen::Idle, _) => StoreVerdict::Serve,
    }
}

/// Opens a handle on the store at a path. `open_cas` outside tests.
type OpenCas = Box<dyn Fn(&'static Upstream, &str) -> Result<llcas_cas_t, String> + Send + Sync>;

/// A handle and the library that opened it. Handles and ids mean nothing to
/// another Xcode's library, so the two are only ever taken together.
#[derive(Clone, Copy)]
struct OpenStore {
    up: &'static Upstream,
    cas: llcas_cas_t,
}

impl OpenStore {
    unsafe fn dispose(self) {
        (self.up.llcas_cas_dispose)(self.cas)
    }
}

/// The library to open the store at `cas_path` with: the one the last build in
/// it recorded, else `default`, the one of the Xcode the proxy started with.
/// They differ when `tuist setup cache` ran before the build's Xcode was
/// selected. A library that is gone (an uninstalled Xcode) falls back too.
fn store_library(cas_path: &str, default: &str) -> Result<&'static Upstream, String> {
    if let Some(recorded) = crate::upstream::recorded_library(Path::new(cas_path)) {
        match Upstream::shared(&recorded.to_string_lossy()) {
            Ok(up) => return Ok(up),
            Err(message) => crate::log_line(&format!("{message}; opening {cas_path} with {default}")),
        }
    }
    Upstream::shared(default)
}

/// Per-local-CAS-path state. Leaked for 'static lifetime: the proxy runs
/// until killed.
pub struct PathState {
    // Opens the store when no build recorded a library (see `store_library`).
    default_library: String,
    open: OpenCas,
    // The handle addressing the store at `cas_path`. Behind a lock because it
    // is REBOUND when the directory is wiped and recreated: an llcas handle
    // holds the store's files open, so after an `rm -rf DerivedData` the old
    // handle keeps answering from the deleted directory's still-open inodes --
    // reads report objects the compiler cannot see, and writes land where
    // nothing will ever read them. Readers hold the guard across their whole
    // FFI call so a swap can never dispose a handle mid-use.
    //
    // `None` is a store that is OUT OF SERVICE. A path is registered before its
    // first open, which runs on a `cas-reopen` thread. `prune_ondisk` and
    // `reopen_cas` both dispose the handle before they open another (llcas only
    // rotates a store as its last handle closes), and an open that then fails
    // must not leave readers a disposed pointer to dereference. Every reader treats
    // `None` as "this store can answer nothing" -- a miss on the read paths, an
    // error on the write ones -- which is exactly what a store we can no longer
    // open is.
    cas: RwLock<Option<OpenStore>>,
    // The on-disk CAS directory this state wraps, kept so a resolve can restat
    // it for wipe detection (see `binding`).
    cas_path: String,
    // The directory identity `cas` is bound to and the state of any reopen.
    // Every resolve takes this lock, so it is never held across an FFI call.
    binding: Mutex<StoreBinding>,
    // Tracks this store's opens, prunes and releases, so one that does not
    // return is reported.
    stalls: &'static StoreStalls,
    // Monotonic counter bumped by every invalidation (a detected wipe or a prune
    // signal). A resolve snapshots it after its wipe check and only commits its
    // known_local / resolved writes if it is unchanged, so a resolve that began
    // under an older store can't reinsert stale marks after the maps were cleared.
    gen_counter: AtomicU64,
    // key digest -> resolved outcome. A local publish updates its entry, so a
    // miss cached during planning turns into a hit once the local build
    // publishes it; misses also carry a timestamp so a key another machine
    // publishes later (overnight CI is the typical writer) stops being served
    // as a miss after NEGATIVE_TTL instead of until the proxy restarts.
    resolved: Mutex<HashMap<Vec<u8>, Resolution>>,
    // Single-flight: concurrent resolves of the same key (the build system
    // plans while the compiler asks) wait for the first instead of
    // duplicating manifest + fetch work.
    inflight: Mutex<HashSet<Vec<u8>>>,
    inflight_cvar: Condvar,
    // Sharded: this set is checked once per manifest entry (~1.9M times per
    // warm build) from every connection thread.
    known_local: [Mutex<HashSet<Vec<u8>>>; 32],
    // Pin the representation with the digest across capability changes.
    publish_cache: Mutex<HashMap<Vec<u8>, (reapi::Digest, Vec<Vec<u8>>, bool)>>,
    // Millis since Proxy.epoch of the last request that touched this path, for
    // idle reclamation. Bumped once per resolve/publish (per action key, not per
    // node), so the maintenance loop can free caches of projects nobody builds.
    last_used: AtomicU64,
    // llcas digest -> how to fetch its frame blob, for every node of every
    // value graph this proxy has answered. Inserted right after get_action
    // (before the resolve replies); once a node is stored locally its inlined
    // bytes are dropped but the digest-only instruction is RETAINED — the
    // build system prunes the on-disk CAS mid-build, and a pruned object
    // under an already-served Hit must stay producible through
    // OP_FETCH_OBJECT (clang fails the build on a missing object). Entries
    // are content-addressed (valid across invalidations and wipes), ~100B
    // each, and capped at MAX_PENDING_OBJECTS by `enforce_cache_bounds`;
    // anything dropped is reconstructible from the instance snapshot in
    // `fetch_object`.
    pending_objects: Mutex<HashMap<Vec<u8>, PendingFetch>>,
    // Manifest roots mapped to descendants that may still need materialization.
    // Registered before the resolve hit is exposed, then narrowed after failed
    // materialization. Retained across invalidation for batched demand repair.
    // Decoded-reference checks also protect writes when this map is absent.
    withheld_roots: Mutex<HashMap<Vec<u8>, Vec<Vec<u8>>>>,
    // A failed preparation must fall through to a fresh action lookup, even if
    // its old instructions (or an incomplete root) are still present.
    failed_prepares: Mutex<HashSet<Vec<u8>>>,
    pub stats_prepares: AtomicU64,
    pub stats_prepare_misses: AtomicU64,
    pub stats_prepare_retained: AtomicU64,
    pub stats_resolves: AtomicU64,
    pub stats_remote_hits: AtomicU64,
    pub stats_misses: AtomicU64,
    // Resolves answered as a miss because the store was being reopened or its
    // reopen had failed (see `check_generation`).
    pub stats_reopen_misses: AtomicU64,
    // Keys answered from the instance's action-cache snapshot (no remote
    // lookup at all).
    pub stats_snapshot_hits: AtomicU64,
    // Objects served through OP_FETCH_OBJECT because a demand load outran the
    // background materializer (or a prune removed a node under a served Hit).
    pub stats_demand_fetched: AtomicU64,
    // Bytes of the blobs those demand loads pulled from the remote, including
    // what a root repair batch-read for them. Background materialization is
    // not in it, which is what tells it apart from the instance's
    // `batch_download_bytes`.
    pub stats_demand_fetched_bytes: AtomicU64,
    pub stats_blobs_fetched: AtomicU64,
    // Blobs that arrived inlined in the GetActionResult response instead of
    // through a separate BatchReadBlobs round-trip (kura's
    // `inline_output_files: ["*"]` extension).
    pub stats_blobs_inlined: AtomicU64,
    // Value graphs whose root was withheld because a node in their closure could
    // not be stored. Each one is a key that resolves again next build instead of
    // being served over a hole. Persistently non-zero means the remote is handing
    // out entries whose blobs it cannot produce.
    pub stats_incomplete_closures: AtomicU64,
    // Demand loads of a withheld root that this proxy declined to answer because
    // the closure was still incomplete. Each one is a build that fails on the
    // ROOT instead of silently storing it and failing on an interior node
    // forever after. Its companion is `stats_withheld_roots_repaired`: the same
    // situation where the missing nodes did land on the retry, which is a build
    // that would have failed and now does not.
    pub stats_withheld_roots_refused: AtomicU64,
    pub stats_withheld_roots_repaired: AtomicU64,
    pub stats_published: AtomicU64,
    pub ms_action: AtomicU64,
    pub ms_filter: AtomicU64,
    pub ms_fetch: AtomicU64,
    pub ms_decode: AtomicU64,
    pub ms_store: AtomicU64,
    // The local half of a publication's cost, separated from the four RPCs it
    // shares `write_duration` with. That one number covering both is why the
    // 40x write regression of 2026-09-02 survived four wrong explanations and
    // is still open: nothing said whether the time was network or disk, so
    // every theory had to be argued instead of read off.
    //
    // Every llcas read a publication makes, from both of the places it makes
    // them (see `encode_node_blob_accounted`), and nothing else: not the memo
    // lookups or the graph bookkeeping around them, which are not what a slow
    // store makes slow.
    //
    // Microseconds, not the milliseconds the counters above use: a read against
    // a store that has not rotated is tens of nanoseconds, and a millisecond
    // counter reports a whole build of them as zero.
    pub us_publish_local: AtomicU64,
    // The reads those microseconds are spread over. The per-read cost is what
    // the store's generation chain changes, so the total is only readable
    // against the count.
    pub stats_publish_nodes_loaded: AtomicU64,
    // Publications skipped because the remote was inside its shed window. The
    // companion to `us_publish_local`: between them, a `write_duration` that
    // moved says which half moved, and a `write_duration` that did not move
    // says whether that is health or silence.
    pub stats_publish_shed: AtomicU64,
    // Uploads a build waited for and saw published, uploads it stopped waiting
    // for with the record still owed, and the milliseconds builds spent waiting.
    // Together they are what synchronous uploads cost a build and how often
    // they fell back to the background.
    pub stats_upload_waited: AtomicU64,
    pub stats_upload_unwaited: AtomicU64,
    pub ms_upload_wait: AtomicU64,
}

/// Fetch instructions for one value-graph node: enough to produce the object
/// on demand without re-resolving its action key.
#[derive(Clone)]
struct PendingFetch {
    blob: reapi::Digest,
    /// Frame bytes the server inlined into the action response; `None` means
    /// the blob must be batch-read.
    contents: Option<Vec<u8>>,
}

/// Removes a running materialization's entry when it ends, including when it
/// panics.
struct RunningJob<'a> {
    jobs: &'a Mutex<HashMap<u64, MaterializeJob>>,
    id: u64,
}

impl Drop for RunningJob<'_> {
    fn drop(&mut self) {
        self.jobs
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&self.id);
    }
}

/// A value graph whose Hit was already answered; the fetch+store work runs on
/// the materializer pool.
struct MaterializeJob {
    cas_path: String,
    remote: Arc<Remote>,
    manifest: Vec<ManifestEntry>,
    observed: u64,
}

/// The instance's complete action-cache map, fetched from the remote in ONE
/// round trip (the Bazel move — complete metadata up front — taken further:
/// Bazel still pays a GetActionResult per action, this answers every one
/// locally). Keys map to node-index lists into a deduplicated node table;
/// index order preserves the ActionResult's output order, so a key's first
/// node is its value root. Makes a completely cold machine — no keylog, no
/// prior build, an agentic sandbox — resolve like a warm one.
#[derive(Clone)]
pub struct Snapshot {
    nodes: Vec<(Vec<u8>, reapi::Digest)>,
    // llcas digest -> index into `nodes`, kept so delta responses (which carry
    // self-contained node tables) can be merged without duplicating nodes.
    node_index: HashMap<Vec<u8>, u32>,
    keys: HashMap<[u8; 32], Vec<u32>>,
    /// Key hashes in wire order. The server encodes full views newest-first,
    /// so this is the pre-materialization priority: on a shared namespace the
    /// snapshot carries every project's history, and warming it in hash order
    /// pulled ~6x this build's content over the WAN before the keys the build
    /// actually needed (the just-published ones, i.e. the newest) were warm.
    key_order: Vec<[u8; 32]>,
    /// Newest write time the server knew when this view was produced; passed
    /// back as the delta watermark on refresh.
    watermark: u64,
}

/// Per-instance snapshot lifecycle. The initial fetch happens in the
/// background off every resolve path; the maintenance loop then keeps a Ready
/// snapshot fresh with deltas, replaces it wholesale on a longer cadence
/// (deltas only ADD — the periodic full fetch is what re-applies the server's
/// presence gate after evictions), retries Absent occasionally (the server
/// may have been upgraded under a long-lived proxy), and bounds the cache by
/// evicting idle instances. While `Fetching` or `Absent`, resolves use the
/// ordinary per-key path.
enum SnapshotState {
    Fetching,
    Ready {
        snapshot: Arc<Snapshot>,
        full_at: Instant,
        refreshed_at: Instant,
        last_used: Instant,
    },
    Absent {
        checked: Instant,
        /// How long to sit on the per-key path before refetching. An hour
        /// when the server definitively has no snapshot support (not-found);
        /// one minute when the fetch ERRORED — errors are transient by
        /// nature (kura answers UNAVAILABLE while a large namespace's
        /// first-ever index build runs, and it completes within a few of
        /// these ticks), and an hour of per-key traffic was the cost of
        /// treating them as permanent.
        retry_after: Duration,
    },
}

impl Snapshot {
    /// Decodes the server's snapshot response. A `"TSNZ"` envelope (magic,
    /// version byte, u64 uncompressed length, zstd stream) — what current kura
    /// always emits — is decompressed into a `"TSNP"` body first; a bare
    /// `"TSNP"` body, which only an OLD kura pod emits (mid mesh-roll, or a
    /// lagging self-hosted node), is decoded directly. Any structural violation
    /// returns `None` and the caller stays on the per-key path rather than
    /// trusting a torn payload.
    fn decode(bytes: &[u8]) -> Option<Snapshot> {
        if bytes.len() >= 13 && &bytes[..4] == b"TSNZ" {
            if bytes[4] != 1 {
                return None;
            }
            let declared = u64::from_le_bytes(bytes[5..13].try_into().ok()?) as usize;
            if declared > SNAPSHOT_DECOMPRESS_MAX_BYTES {
                return None;
            }
            // Decode the stream through a reader capped at `declared + 1` bytes,
            // so a payload whose stream expands PAST its declared length (a zip
            // bomb, or a corrupt frame) is rejected after one extra byte rather
            // than allocating unboundedly. `decode_all` expands the whole stream
            // into a Vec first — the length check below never gets to run. The
            // cap is `declared + 1 <= SNAPSHOT_DECOMPRESS_MAX_BYTES + 1`, so the
            // allocation is bounded regardless of what the stream claims.
            use std::io::Read as _;
            let mut decoder = zstd::stream::read::Decoder::new(&bytes[13..]).ok()?;
            let mut body = Vec::new();
            decoder
                .take(declared as u64 + 1)
                .read_to_end(&mut body)
                .ok()?;
            if body.len() != declared {
                return None;
            }
            return Self::decode_body(&body);
        }
        Self::decode_body(bytes)
    }

    /// Decodes a bare `"TSNP"` body: `"TSNP"` + version byte, u64 write-time
    /// watermark, node table, per-key node-index lists.
    fn decode_body(bytes: &[u8]) -> Option<Snapshot> {
        fn take<'a>(bytes: &mut &'a [u8], n: usize) -> Option<&'a [u8]> {
            if bytes.len() < n {
                return None;
            }
            let (head, tail) = bytes.split_at(n);
            *bytes = tail;
            Some(head)
        }
        fn take_u32(bytes: &mut &[u8]) -> Option<u32> {
            Some(u32::from_le_bytes(take(bytes, 4)?.try_into().ok()?))
        }
        let mut bytes = bytes;
        if take(&mut bytes, 4)? != b"TSNP" || take(&mut bytes, 1)? != [2] {
            return None;
        }
        let watermark = u64::from_le_bytes(take(&mut bytes, 8)?.try_into().ok()?);
        let node_count = take_u32(&mut bytes)? as usize;
        let mut nodes = Vec::with_capacity(node_count);
        for _ in 0..node_count {
            let len = take(&mut bytes, 1)?[0] as usize;
            let llcas = take(&mut bytes, len)?.to_vec();
            let blob_hash = take(&mut bytes, 32)?;
            let size = u64::from_le_bytes(take(&mut bytes, 8)?.try_into().ok()?);
            nodes.push((
                llcas,
                reapi::Digest {
                    hash: reapi::hex(blob_hash),
                    size_bytes: size as i64,
                },
            ));
        }
        let key_count = take_u32(&mut bytes)? as usize;
        let mut keys = HashMap::with_capacity(key_count);
        let mut key_order = Vec::with_capacity(key_count);
        for _ in 0..key_count {
            let action_hash: [u8; 32] = take(&mut bytes, 32)?.try_into().ok()?;
            let entry_count = take_u32(&mut bytes)? as usize;
            let mut indexes = Vec::with_capacity(entry_count);
            for _ in 0..entry_count {
                let index = take_u32(&mut bytes)?;
                if index as usize >= nodes.len() {
                    return None;
                }
                indexes.push(index);
            }
            if indexes.is_empty() {
                return None;
            }
            keys.insert(action_hash, indexes);
            key_order.push(action_hash);
        }
        let node_index = nodes
            .iter()
            .enumerate()
            .map(|(index, (llcas, _))| (llcas.clone(), index as u32))
            .collect();
        Some(Snapshot {
            nodes,
            node_index,
            keys,
            key_order,
            watermark,
        })
    }

    /// Merges a delta view into this one: delta node tables are
    /// self-contained, so nodes are interned by llcas digest and the delta's
    /// keys are remapped onto this snapshot's table. Deltas only add or
    /// replace keys — retraction happens through the periodic full refresh.
    fn merge(&mut self, delta: &Snapshot) {
        let mut remap = Vec::with_capacity(delta.nodes.len());
        for (llcas, blob) in &delta.nodes {
            let index = *self.node_index.entry(llcas.clone()).or_insert_with(|| {
                self.nodes.push((llcas.clone(), blob.clone()));
                (self.nodes.len() - 1) as u32
            });
            remap.push(index);
        }
        let mut fresh_order = Vec::new();
        for (hash, indexes) in &delta.keys {
            if self
                .keys
                .insert(
                    *hash,
                    indexes.iter().map(|&index| remap[index as usize]).collect(),
                )
                .is_none()
            {
                fresh_order.push(*hash);
            }
        }
        // Delta keys are the newest this snapshot knows; keep them at the
        // front of the warm priority.
        self.key_order.splice(0..0, fresh_order);
        self.watermark = self.watermark.max(delta.watermark);
    }

    /// The manifest for an action key's sha256, if the snapshot holds it.
    fn manifest(&self, key_hash: &[u8; 32]) -> Option<Vec<ManifestEntry>> {
        let indexes = self.keys.get(key_hash)?;
        Some(
            indexes
                .iter()
                .map(|&index| {
                    let (llcas, blob) = &self.nodes[index as usize];
                    ManifestEntry {
                        llcas_digest: llcas.clone(),
                        blob: blob.clone(),
                        contents: None,
                    }
                })
                .collect(),
        )
    }
}

impl PathState {
    /// The state for the store at `cas_path`, serving from `cas`. Without a
    /// handle the store reads as `Reopen::Released`, and its next use opens it
    /// through `open`, which also serves every reopen.
    fn new(
        default_library: String,
        open: OpenCas,
        cas: Option<OpenStore>,
        cas_path: &str,
        last_used: u64,
        stalls: &'static StoreStalls,
    ) -> Self {
        let (generation, reopen) = match cas {
            Some(_) => (cas_generation(cas_path), Reopen::Idle),
            None => (None, Reopen::Released),
        };
        PathState {
            default_library,
            open,
            cas: RwLock::new(cas),
            cas_path: cas_path.to_string(),
            binding: Mutex::new(StoreBinding { generation, reopen, open_started: None }),
            stalls,
            gen_counter: AtomicU64::new(0),
            resolved: Mutex::new(HashMap::new()),
            inflight: Mutex::new(HashSet::new()),
            inflight_cvar: Condvar::new(),
            known_local: std::array::from_fn(|_| Mutex::new(HashSet::new())),
            publish_cache: Mutex::new(HashMap::new()),
            last_used: AtomicU64::new(last_used),
            pending_objects: Mutex::new(HashMap::new()),
            withheld_roots: Mutex::new(HashMap::new()),
            failed_prepares: Mutex::new(HashSet::new()),
            stats_prepares: AtomicU64::new(0),
            stats_prepare_misses: AtomicU64::new(0),
            stats_prepare_retained: AtomicU64::new(0),
            stats_resolves: AtomicU64::new(0),
            stats_remote_hits: AtomicU64::new(0),
            stats_misses: AtomicU64::new(0),
            stats_reopen_misses: AtomicU64::new(0),
            stats_snapshot_hits: AtomicU64::new(0),
            stats_demand_fetched: AtomicU64::new(0),
            stats_demand_fetched_bytes: AtomicU64::new(0),
            stats_blobs_fetched: AtomicU64::new(0),
            stats_blobs_inlined: AtomicU64::new(0),
            stats_incomplete_closures: AtomicU64::new(0),
            stats_withheld_roots_refused: AtomicU64::new(0),
            stats_withheld_roots_repaired: AtomicU64::new(0),
            stats_published: AtomicU64::new(0),
            ms_action: AtomicU64::new(0),
            ms_filter: AtomicU64::new(0),
            ms_fetch: AtomicU64::new(0),
            ms_decode: AtomicU64::new(0),
            ms_store: AtomicU64::new(0),
            us_publish_local: AtomicU64::new(0),
            stats_publish_nodes_loaded: AtomicU64::new(0),
            stats_publish_shed: AtomicU64::new(0),
            stats_upload_waited: AtomicU64::new(0),
            stats_upload_unwaited: AtomicU64::new(0),
            ms_upload_wait: AtomicU64::new(0),
        }
    }

    fn printed_node_id(&self, digest: &[u8]) -> Option<String> {
        let cas_guard = self.cas.read().unwrap();
        let OpenStore { up, cas } = (*cas_guard)?;
        unsafe {
            up.print_digest(cas, llcas_digest_t {
                data: digest.as_ptr(),
                size: digest.len(),
            })
        }
    }

    fn shard(&self, digest: &[u8]) -> &Mutex<HashSet<Vec<u8>>> {
        &self.known_local[digest.first().copied().unwrap_or(0) as usize % 32]
    }

    /// Whether a demand load could still produce this digest even though it is
    /// not (yet) on disk: its fetch instructions are registered, so serving a
    /// Hit that references it is safe.
    fn fetchable(&self, digest: &[u8]) -> bool {
        self.pending_objects.lock().unwrap().contains_key(digest)
    }

    fn resolved_value_available(&self, digest: &[u8]) -> bool {
        if self.failed_prepares.lock().unwrap().contains(digest) {
            if !self.graph_present(digest) {
                return false;
            }
            self.failed_prepares.lock().unwrap().remove(digest);
            return true;
        }
        self.load_present(digest) || self.fetchable(digest)
    }

    /// Advances the store fence and clears trusted local-presence marks after
    /// pruning, release, or loss of a cached value. Content-addressed metadata
    /// remains available for validated demand repair; a successful reopen of
    /// a replaced directory separately clears cached action resolutions.
    ///
    /// Bump the fence before clearing presence marks so an in-flight operation
    /// either commits before the clear or observes the new generation and
    /// discards its stale writes.
    fn invalidate(&self) {
        self.gen_counter.fetch_add(1, Ordering::SeqCst);
        // Only the known-local marks are cleared. They are trusted WITHOUT an
        // on-disk probe (they make resolve skip fetching manifest nodes), so a
        // stale mark hands a consumer a graph with missing objects. The
        // `resolved` key->value map is deliberately KEPT: every cached Hit is
        // re-verified on disk before it is served (see `fast_path`'s
        // `load_present` guard), so pruned or wiped values self-heal per key.
        // Clearing it wholesale meant one mid-build prune signal threw away
        // the read-ahead wavefront's work and sent every later lookup back to
        // the remote (measured: ~2x the remote round trips of the key set).
        // Keeping it is only safe while that guard probes the store the
        // consumer reads: a wipe must take the stale handle out of service (see
        // `reopen_cas`) BEFORE this runs, or every retained Hit is re-verified
        // against the deleted store and served as a `missing object` build
        // failure.
        for shard in &self.known_local {
            shard.lock().unwrap().clear();
        }
        // `pending_objects` is also KEPT: entries are content-addressed fetch
        // instructions, valid for any incarnation of the store — after a wipe
        // they let demand loads refill exactly what is asked for.
        //
        // Keep the manifest's repair list beside its content-addressed fetch
        // instructions. A later demand fetch batches the missing descendants.
    }

    /// Bound manifest repair metadata and drop each evicted root's instruction
    /// with it. Snapshot fallback can reconstruct instructions later; decoded
    /// references must still be checked before storing those nodes.
    fn enforce_withheld_bound(&self, cap: usize) {
        // Registration takes these locks in the same order, while also holding
        // `resolved`. Keep eviction atomic with respect to that registration.
        let mut withheld = self.withheld_roots.lock().unwrap();
        if withheld.len() <= cap {
            return;
        }
        let dropped = std::mem::take(&mut *withheld);
        let mut pending = self.pending_objects.lock().unwrap();
        for root in dropped.keys() {
            pending.remove(root);
        }
    }

    /// Opens a handle with the library of the Xcode that builds in the store.
    fn open_store(&self) -> Result<OpenStore, String> {
        let up = store_library(&self.cas_path, &self.default_library)?;
        Ok(OpenStore { up, cas: (self.open)(up, &self.cas_path)? })
    }

    /// Rebinds `cas` to the store that now lives at `cas_path`, releasing the
    /// handle to the previous one. Called when a wipe is detected: an llcas
    /// handle keeps the store's files open, so a deleted directory's inodes stay
    /// alive and reachable THROUGH THAT HANDLE ALONE. Everything the proxy does
    /// with it afterwards addresses a store no other process can see -- and
    /// silently: the reads answer SUCCESS and the writes report success.
    /// Dropping the marks is not enough on its own, because `load_present`
    /// re-learns them from that same handle.
    ///
    /// The stale handle leaves the slot and is disposed BEFORE the fresh one is
    /// opened, the order `prune_ondisk` uses, so the open never runs beside a
    /// handle of ours on the same path. Taking it under the write lock means no
    /// thread is inside a call with it. Readers see the empty slot as out of
    /// service meanwhile, and it stays empty if the open fails. Disposing
    /// (rather than leaking) also lets go of the deleted store's inodes, which
    /// is what actually returns the disk the user meant to free.
    ///
    /// The marks are dropped as soon as the slot is empty. A probe through the
    /// stale handle finished before the write lock was granted, so the resolve
    /// that made it observed the counter before this bump and `committable`
    /// drops its writes.
    ///
    /// Blocks for as long as the upstream dispose and open take, so outside
    /// tests only the `cas-reopen` thread `check_generation` starts calls it.
    fn reopen_cas(&self) -> Result<(), String> {
        let stale = self.cas.write().unwrap().take();
        self.invalidate();
        self.publish_cache.lock().unwrap().clear();
        if let Some(stale) = stale {
            unsafe { stale.dispose() };
        }
        let fresh = self.open_store()?;
        *self.cas.write().unwrap() = Some(fresh);
        Ok(())
    }

    /// Runs the open or reopen `check_generation` claimed and records how it
    /// ended. `target` is the directory identity observed before the open, so a
    /// wipe that lands during it still reads as a change afterwards.
    fn finish_reopen(&self, target: CasGeneration) {
        // A store never bound to a directory identity has not been opened yet.
        let first = self.binding.lock().unwrap().generation.is_none();
        let (verb, what) = if first {
            ("open", "opening the store")
        } else {
            ("reopen", "reopening the store")
        };
        let started = Instant::now();
        let replaced = generation_changed(self.binding.lock().unwrap().generation, Some(target));
        let outcome: Result<(), String> = self.stalls.watch(&self.cas_path, what, || {
            self.reopen_cas()?;
            if replaced {
                self.resolved.lock().unwrap().clear();
                self.failed_prepares.lock().unwrap().clear();
                crate::log_line(&format!(
                    "cas store replaced: discarded cached action results for {}",
                    self.cas_path
                ));
            }
            Ok(())
        });
        {
            let mut binding = self.binding.lock().unwrap();
            binding.open_started = None;
            match &outcome {
                Ok(()) => {
                    binding.generation = Some(target);
                    binding.reopen = Reopen::Idle;
                }
                Err(_) => binding.reopen = Reopen::Failed { at: Instant::now() },
            }
        }
        let elapsed = started.elapsed().as_millis();
        match outcome {
            Ok(()) => crate::log_line(&format!(
                "cas {verb} took {elapsed}ms for {}",
                self.cas_path
            )),
            Err(message) => crate::log_line(&format!(
                "cas {verb} failed after {elapsed}ms for {}: {message}; resolves on it answer misses until a retry opens it",
                self.cas_path
            )),
        }
    }

    /// Claims the store to release its handle, returning the state the claim
    /// replaced, or `None` when a reopen or a prune owns it or it is already
    /// released. A failed reopen's empty slot can be claimed, so a store that
    /// is gone stops retrying its open.
    fn claim_for_release(&self) -> Option<Reopen> {
        let mut binding = self.binding.lock().unwrap();
        let previous = binding.reopen;
        if !matches!(previous, Reopen::Idle | Reopen::Failed { .. }) {
            return None;
        }
        binding.reopen = Reopen::InFlight;
        Some(previous)
    }

    /// Disposes the handle the caller claimed with `claim_for_release`, leaving
    /// the store `Released` for its next use to reopen.
    ///
    /// The upstream store keeps every standalone object it has loaded mapped
    /// until its handle is disposed, and every mapping pins a vnode, so a handle
    /// kept for the proxy's lifetime holds one for every leaf a build ever
    /// loaded through it. Disposing is also what lets a deleted store's unlinked
    /// files go.
    fn release(&self) {
        // Under the write lock, so no reader is inside a call with the handle.
        let stale = self.cas.write().unwrap().take();
        self.invalidate();
        self.publish_cache.lock().unwrap().clear();
        if let Some(stale) = stale {
            unsafe { stale.dispose() };
        }
        self.binding.lock().unwrap().reopen = Reopen::Released;
    }

    /// Releases the handle on a `cas-release` thread, unless something else
    /// owns the slot, it is already released, or `busy` says work still needs
    /// the store. The claim is taken here, so resolves answer misses from now
    /// until the dispose ends, and the maintenance loop never waits for a
    /// dispose that blocks.
    ///
    /// `busy` is asked again once the store is claimed. Work that starts after
    /// that finds the store out of service and waits for its reopen, so nothing
    /// can start between the answer and the dispose.
    fn start_release(&'static self, reason: String, busy: impl Fn() -> bool) {
        if busy() {
            return;
        }
        let Some(previous) = self.claim_for_release() else {
            return;
        };
        if busy() {
            self.binding.lock().unwrap().reopen = previous;
            return;
        }
        let spawned = std::thread::Builder::new().name("cas-release".into()).spawn({
            let reason = reason.clone();
            move || self.release_because(&reason)
        });
        if spawned.is_err() {
            self.release_because(&reason);
        }
    }

    fn release_because(&self, reason: &str) {
        self.stalls
            .watch(&self.cas_path, "releasing the store", || self.release());
        crate::log_line(&format!("released the handle on {}: {reason}", self.cas_path));
    }

    /// Bounds the on-disk store to `limit_bytes` PER GENERATION and deletes the
    /// generations that fall off the chain, returning the bytes reclaimed.
    ///
    /// This lives in the proxy because a store only rotates once nothing holds
    /// it open, and on a machine running the proxy the proxy's handle does.
    ///
    /// The store is claimed for the whole prune (see `claim_for_prune`), so
    /// lookups answer misses instead of waiting for it, and the write lock is
    /// held only to take the handle out and to put the fresh one in, never
    /// across the dispose, prune, or open, any of which can block.
    fn prune_ondisk(&self, limit_bytes: u64) -> Result<u64, String> {
        let Some(released) = self.claim_for_prune() else {
            return Err("the store is being reopened or pruned".into());
        };
        let outcome = self.stalls.watch(&self.cas_path, "pruning the store", || {
            self.rotate_and_prune(limit_bytes, !released)
        });
        self.release_prune_claim(released);
        outcome
    }

    /// Claims the store for a prune, returning whether its handle had been
    /// released, or `None` when a reopen or another prune already owns it. A
    /// claimed store reads as `Reopen::InFlight`, so `check_generation` answers
    /// `false` for it and starts no reopen of its own, and only one prune or
    /// reopen handles the slot at a time.
    fn claim_for_prune(&self) -> Option<bool> {
        let mut binding = self.binding.lock().unwrap();
        let released = match binding.reopen {
            Reopen::InFlight => return None,
            Reopen::Released => true,
            Reopen::Idle | Reopen::Failed { .. } => false,
        };
        binding.reopen = Reopen::InFlight;
        Some(released)
    }

    /// Ends a prune's claim. A released store stays released for its next use
    /// to reopen. Any other prune whose reopen failed left the slot empty, which
    /// is marked `Failed` so `check_generation` retries the open on its own
    /// thread.
    fn release_prune_claim(&self, released: bool) {
        let out_of_service = self.cas.read().unwrap().is_none();
        self.binding.lock().unwrap().reopen = match (out_of_service, released) {
            (false, _) => Reopen::Idle,
            (true, true) => Reopen::Released,
            (true, false) => Reopen::Failed { at: Instant::now() },
        };
    }

    /// Disposes the handle, prunes the store with nothing of ours holding it
    /// (`prune_store`), and opens a fresh handle when `reopen`. The caller holds
    /// the claim.
    fn rotate_and_prune(&self, limit_bytes: u64, reopen: bool) -> Result<u64, String> {
        // Under the write lock, so no reader is inside a call with the handle.
        // Readers see the empty slot as out of service until the fresh handle is
        // installed.
        let stale = self.cas.write().unwrap().take();
        // A prune removes objects from the store IN PLACE. Our known-local marks
        // are trusted without an on-disk probe, so a surviving mark for a
        // collected blob hands a consumer a graph with holes -- the same hazard
        // OP_INVALIDATE exists for. Nothing learns a mark while the slot is
        // empty, so dropping them here covers the whole prune, including one
        // that then errors.
        self.invalidate();
        self.publish_cache.lock().unwrap().clear();
        if let Some(stale) = stale {
            unsafe { stale.dispose() };
        }
        let pruned = prune_store(&self.cas_path, limit_bytes);
        if !reopen {
            return pruned.map(|pruned| pruned.reclaimed);
        }

        // A store that will not reopen stays out of service, and
        // `release_prune_claim` leaves it to the reopen retry.
        match self.open_store() {
            Ok(fresh) => *self.cas.write().unwrap() = Some(fresh),
            Err(message) => crate::log_line(&format!(
                "proxy prune: could not reopen {}: {message}",
                self.cas_path
            )),
        }
        pruned.map(|pruned| pruned.reclaimed)
    }

    /// Validate the complete local graph while keeping all ids on one handle.
    fn graph_present(&self, digest: &[u8]) -> bool {
        let guard = self.cas.read().unwrap();
        let Some(OpenStore { up, cas }) = *guard else { return false };
        unsafe {
            let mut id = llcas_objectid_t { opaque: 0 };
            let mut error = std::ptr::null_mut();
            let failed = (up.llcas_cas_get_objectid)(
                cas,
                llcas_digest_t {
                    data: digest.as_ptr(),
                    size: digest.len(),
                },
                &mut id,
                &mut error,
            );
            if !error.is_null() {
                (up.llcas_string_dispose)(error);
            }
            !failed && crate::local_graph_is_available(up, cas, id)
        }
    }

    /// A cheap root-only presence probe for manifest filtering and resolve.
    fn load_present(&self, digest: &[u8]) -> bool {
        // Held across the probe: a concurrent `reopen_cas` must not dispose the
        // handle between the objectid lookup and the containment check.
        let cas_guard = self.cas.read().unwrap();
        // Out of service (see `cas`): the honest answer is the one a wiped store
        // gives, which sends the caller back to the remote.
        let Some(OpenStore { up, cas }) = *cas_guard else { return false };
        unsafe {
            let digest_t = llcas_digest_t {
                data: digest.as_ptr(),
                size: digest.len(),
            };
            let mut id = llcas_objectid_t { opaque: 0 };
            let mut error: *mut std::ffi::c_char = std::ptr::null_mut();
            if (up.llcas_cas_get_objectid)(cas, digest_t, &mut id, &mut error) {
                if !error.is_null() {
                    (up.llcas_string_dispose)(error);
                }
                return false;
            }
            // Existence check, not a data load: this runs once per served hit
            // and once per manifest-entry probe, so loading object bytes here
            // put real I/O on the resolve path (thousands of loads per warm
            // build). A wiped or pruned store answers NOTFOUND either way,
            // which is all the stale-hit guard needs.
            let mut contains_error: *mut std::ffi::c_char = std::ptr::null_mut();
            let result =
                (up.llcas_cas_contains_object)(cas, id, false, &mut contains_error);
            if !contains_error.is_null() {
                (up.llcas_string_dispose)(contains_error);
            }
            result == LLCAS_LOOKUP_RESULT_SUCCESS
        }
    }
}

/// Whether writes from a resolve that observed generation `observed` may still
/// be committed: only if no wipe or prune advanced the path's `gen_counter`
/// since. A stale resolve's known_local / resolved inserts describe a store that
/// has been replaced, so they must be dropped rather than trusted.
fn committable(observed: u64, current: u64) -> bool {
    observed == current
}

// The proxy is single-process and owns these raw handles for its lifetime;
// the llcas API is thread-safe (the same handles are shared across worker
// threads inside compiler processes too).
unsafe impl Send for PathState {}
unsafe impl Sync for PathState {}

/// One queued view refresh: the instance's client, the action key, and the
/// manifest to re-publish.
/// A per-key hit queued for background re-publish, with the tags bound when it
/// was queued rather than when it drains: the drain runs on a maintenance tick,
/// by which point the checkout may have moved.
struct ViewRefresh {
    remote: Arc<Remote>,
    key: Vec<u8>,
    manifest: Vec<ManifestEntry>,
    branch: Option<String>,
    trunk: Option<String>,
    /// Carried so a refresh that never happens can release its claim.
    dedup: RefreshKey,
}

/// What makes a refresh distinct: the instance it belongs to, the action, and the
/// tags it would write.
///
/// All four matter. The key alone collides across projects, and it collides
/// across branches, which is worse: a feature build refreshing a key would
/// suppress the later trunk hit for it, for the proxy's lifetime, and that hit is
/// the only thing that reclaims the entry into the trunk view.
type RefreshKey = (String, Vec<u8>, Option<String>, Option<String>);

/// Shares blob bytes between concurrent materializers and manifest repairs.
/// Entries live only for the network request, not as another persistent cache.
#[derive(Default)]
struct SharedBlobReads {
    pending: Mutex<HashMap<(usize, String), Arc<SharedBlobRead>>>,
}

#[derive(Default)]
struct SharedBlobRead {
    result: Mutex<Option<Result<Option<Vec<u8>>, String>>>,
    ready: Condvar,
}

struct SharedBlobReadOwner<'a> {
    reads: &'a SharedBlobReads,
    remote: usize,
    owned: Vec<(reapi::Digest, Arc<SharedBlobRead>)>,
}

impl Drop for SharedBlobReadOwner<'_> {
    fn drop(&mut self) {
        let mut pending = self.reads.pending.lock().unwrap();
        for (digest, read) in &self.owned {
            let mut result = read.result.lock().unwrap();
            if result.is_none() {
                *result = Some(Err("blob fetch interrupted".into()));
            }
            read.ready.notify_all();
            pending.remove(&(self.remote, digest.hash.clone()));
        }
    }
}

impl SharedBlobReads {
    fn read(
        &self,
        remote: usize,
        digests: &[reapi::Digest],
        mut fetch: impl FnMut(&[reapi::Digest]) -> Result<HashMap<String, Vec<u8>>, String>,
    ) -> Result<HashMap<String, Vec<u8>>, String> {
        let mut blobs = HashMap::new();
        // The transport releases each completed working batch. This outer
        // sharing layer must do the same, or it strands readers behind later
        // batches even though their transport reads have already completed.
        for batch in reapi::chunk_digests(digests) {
            blobs.extend(self.read_batch(remote, batch, &mut fetch)?);
        }
        Ok(blobs)
    }

    fn read_batch(
        &self,
        remote: usize,
        digests: &[reapi::Digest],
        fetch: impl FnOnce(&[reapi::Digest]) -> Result<HashMap<String, Vec<u8>>, String>,
    ) -> Result<HashMap<String, Vec<u8>>, String> {
        let mut owner = SharedBlobReadOwner {
            reads: self,
            remote,
            owned: Vec::new(),
        };
        let mut wanted = Vec::with_capacity(digests.len());
        {
            let mut pending = self.pending.lock().unwrap();
            for digest in digests {
                let read = pending
                    .entry((remote, digest.hash.clone()))
                    .or_insert_with(|| {
                        let read = Arc::new(SharedBlobRead::default());
                        owner.owned.push((digest.clone(), read.clone()));
                        read
                    })
                    .clone();
                wanted.push((digest.hash.clone(), read));
            }
        }
        if !owner.owned.is_empty() {
            let owned: Vec<_> = owner
                .owned
                .iter()
                .map(|(digest, _)| digest.clone())
                .collect();
            let fetched = fetch(&owned);
            for (digest, read) in &owner.owned {
                *read.result.lock().unwrap() = Some(match &fetched {
                    Ok(blobs) => Ok(blobs.get(&digest.hash).cloned()),
                    Err(message) => Err(message.clone()),
                });
                read.ready.notify_all();
            }
        }
        // Complete our own reads before waiting on other batches: overlapping
        // batches can each own nodes the other needs. Drop also wakes followers
        // on unwinding, so a caught worker panic cannot strand compiler workers.
        drop(owner);
        let mut blobs = HashMap::new();
        for (hash, read) in wanted {
            let mut result = read.result.lock().unwrap();
            while result.is_none() {
                result = read.ready.wait(result).unwrap();
            }
            if let Some(bytes) = result.as_ref().unwrap().as_ref().map_err(Clone::clone)? {
                blobs.insert(hash, bytes.clone());
            }
        }
        Ok(blobs)
    }
}

/// Result of a coalesced demand fetch, taken by exactly one waiter.
enum DemandResult {
    Present(Vec<u8>),
    Missing,
    Failed(String),
}

/// Coalesces concurrent single-object demand fetches (OP_FETCH_OBJECT, one per
/// compiler worker that outran the materializer) into shared `BatchReadBlobs`
/// calls. A demand build fetched ~7000 objects one round trip each over the
/// WAN; the RTT, not bandwidth, dominated that time. Compiler workers issue
/// their misses in parallel, so a leader drains everything pending into one
/// batch while followers accumulate during its round trip — the batch size
/// self-clocks to the worker concurrency with no fixed wait.
#[derive(Default)]
struct DemandBatch {
    /// Digests waiting to be fetched, deduped by hash.
    pending: HashMap<String, reapi::Digest>,
    /// Fetched results keyed by hash; each removed by the waiter that wanted it.
    results: HashMap<String, DemandResult>,
    /// Whether a leader is currently draining/fetching.
    leader_active: bool,
}

struct DemandCoalescer {
    batch: Mutex<DemandBatch>,
    ready: Condvar,
}

impl DemandCoalescer {
    fn new() -> DemandCoalescer {
        DemandCoalescer {
            batch: Mutex::new(DemandBatch::default()),
            ready: Condvar::new(),
        }
    }

    /// Fetches one blob, coalescing with concurrent callers into shared batch
    /// reads. `fetch_batch` performs the actual multi-blob read; only the
    /// leader of each batch invokes it, and every caller passes the same
    /// closure (a read against the shared remote), so which thread leads does
    /// not matter. Blocking here is free: the caller is a compiler worker
    /// thread that a demand load already parks on network I/O.
    ///
    /// Each result is a one-shot mailbox consumed by the first thread to read
    /// it, so two threads demanding the SAME digest concurrently may each
    /// fetch it — a rare redundant read, never a wrong or dropped result.
    fn fetch<F>(&self, digest: &reapi::Digest, fetch_batch: F) -> Result<Option<Vec<u8>>, String>
    where
        F: Fn(&[reapi::Digest]) -> Result<HashMap<String, Vec<u8>>, String>,
    {
        let hash = digest.hash.clone();
        let mut batch = self.batch.lock().unwrap();
        loop {
            if let Some(result) = batch.results.remove(&hash) {
                // Drop any pending entry we (or a same-hash sibling) registered
                // but that another leader's fetch already satisfied — otherwise
                // it lingers and a later batch re-fetches it, leaking its result.
                batch.pending.remove(&hash);
                return match result {
                    DemandResult::Present(bytes) => Ok(Some(bytes)),
                    DemandResult::Missing => Ok(None),
                    DemandResult::Failed(message) => Err(message),
                };
            }
            batch.pending.insert(hash.clone(), digest.clone());
            if batch.leader_active {
                // A leader is draining/fetching; wait for it to fill results.
                batch = self.ready.wait(batch).unwrap();
                continue;
            }
            // Lead this batch. If alone, linger briefly so a near-simultaneous
            // straggler can join; once batches flow the accumulation during the
            // previous round trip means we are rarely alone.
            batch.leader_active = true;
            if batch.pending.len() == 1 {
                drop(batch);
                std::thread::sleep(DEMAND_BATCH_LINGER);
                batch = self.batch.lock().unwrap();
            }
            let digests: Vec<reapi::Digest> = batch.pending.values().cloned().collect();
            let hashes: Vec<String> = batch.pending.keys().cloned().collect();
            batch.pending.clear();
            drop(batch);

            // Network round trip outside the lock so followers keep queueing.
            let fetched = fetch_batch(&digests);

            batch = self.batch.lock().unwrap();
            match fetched {
                Ok(mut map) => {
                    for hash in hashes {
                        let result = match map.remove(&hash) {
                            Some(bytes) => DemandResult::Present(bytes),
                            None => DemandResult::Missing,
                        };
                        batch.results.insert(hash, result);
                    }
                }
                Err(message) => {
                    for hash in hashes {
                        batch
                            .results
                            .insert(hash, DemandResult::Failed(message.clone()));
                    }
                }
            }
            batch.leader_active = false;
            self.ready.notify_all();
            // Loop: our own hash is now in results (or a follower took it and
            // we re-enqueue for the next batch — correct either way).
        }
    }
}

/// What setup recorded for an instance, memoized so a publish does not re-read
/// the registry file.
struct SourceContext {
    read_at: Instant,
    /// The fingerprint of the sources file this was read from. Setup changes a
    /// project's upload policy by replacing the file, and the build it runs next
    /// starts publishing within seconds, so a replaced file is re-read at once
    /// rather than when the TTL runs out.
    sources: Option<SourcesFingerprint>,
    trunk: Option<String>,
    ci_branch: Option<String>,
    upload: bool,
    store_size_limit: Option<u64>,
}

/// How long a recorded context is reused while the sources file is unchanged.
const GIT_CONTEXT_TTL: Duration = Duration::from_secs(15);

/// What is on disk at the sources registry's path, identified without reading
/// it: two `stat`s return the same fingerprint only if nothing wrote the file in
/// between. Setup swaps the file in by rename, which is a new inode, and the
/// change time moves on any other write, since no writer can set it back.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
struct SourcesFingerprint {
    device: u64,
    inode: u64,
    changed_seconds: i64,
    changed_nanoseconds: i64,
}

fn sources_fingerprint(path: &Path) -> Option<SourcesFingerprint> {
    use std::os::unix::fs::MetadataExt;
    let metadata = std::fs::metadata(path).ok()?;
    Some(SourcesFingerprint {
        device: metadata.dev(),
        inode: metadata.ino(),
        changed_seconds: metadata.ctime(),
        changed_nanoseconds: metadata.ctime_nsec(),
    })
}

/// The (branch, trunk) pair `source_context` resolves, cloned out from under the
/// cache lock.
struct SourceBranches {
    branch: Option<String>,
    trunk: Option<String>,
    upload: bool,
    store_size_limit: Option<u64>,
}

/// What `tuist setup cache` recorded for an instance.
///
/// Note what is NOT here: the checkout. Nothing about a publish is read from the
/// working copy, which is what makes a moved, renamed, or duplicated one unable
/// to mis-attribute a build.
#[derive(serde::Deserialize)]
struct RegisteredSource {
    /// The branch `tuist setup cache` saw in the CI job's environment, recorded
    /// ONLY on CI. A launchd agent does not inherit the job's environment, so the
    /// provider's branch variable is unreachable from here and the command inside
    /// the job has to hand it over.
    ///
    /// `None` off CI, and that is the design rather than a gap: the snapshot is
    /// what trunk looks like as CI built it, so CI is the only publisher whose
    /// branch has to be right. A local publish goes out untagged, stays out of
    /// every trunk view, and is still stored and served per key.
    #[serde(default, rename = "branch")]
    ci_branch: Option<String>,
    /// The project's default branch, as the server knows it. Which branch is
    /// trunk is a property of the project, not of how this machine happened to
    /// clone it (a fork, a mirror, or a clone whose remote head was never set all
    /// get it wrong locally). `None` when setup could not reach the server, which
    /// means no scoping: what a client too old to ask for it already gets.
    #[serde(default)]
    trunk: Option<String>,
    /// The project's `xcodeCache.upload`.
    ///
    /// The plugin checks this too, from a compiler option, but that option only
    /// reaches Swift: swift-build's `CASOptions` carries a plugin PATH and no
    /// plugin options, so the CAS it creates for its Clang caching has no idea
    /// what the project asked for and defaults to uploading. The proxy is the
    /// only place that sees both lanes, so it is where the policy is enforced.
    ///
    /// Absent is permissive: nothing recorded is nothing to withhold.
    #[serde(default = "uploads_by_default")]
    upload: bool,
    /// The project's `xcodeCache.storeSizeLimit`, in bytes: what `bound_stores`
    /// prunes the project's stores back to. Absent is unbounded.
    #[serde(default, rename = "storeSizeLimit")]
    store_size_limit: Option<u64>,
}

fn uploads_by_default() -> bool {
    true
}

pub struct Proxy {
    // Replaceable: the endpoint an account is served from moves when its cache
    // is placed in another region, and this process outlives the value it was
    // launched with. See `refresh_endpoint`.
    grpc_url: RwLock<String>,
    // Epoch-ms of the last endpoint resolution, so the sweep can carry the
    // interval without a timer of its own. 0 means never resolved.
    endpoint_resolved_at_ms: AtomicU64,
    // Bumped on every adoption. Only ever compared for equality.
    endpoint_generation: AtomicU64,
    // An endpoint the last resolution preferred over a healthy current one,
    // awaiting a second resolution that agrees. See `endpoint_verdict`.
    endpoint_candidate: Mutex<Option<String>>,
    tokens: Arc<TokenProvider>,
    project_tokens: Mutex<HashMap<String, Arc<TokenProvider>>>,
    upstream_plugin: String,
    // Monotonic base for per-path last-used timestamps (see PathState.last_used).
    epoch: Instant,
    // One REAPI client per account/project instance, created on first use.
    // Clients for a project share its token provider across endpoint changes.
    // Each client is stamped with the endpoint generation it was built
    // against, because a client outlives the address it dialled. Publication
    // and adoption cannot be ordered against each other -- two first-sight
    // requests race, and the slower one can publish a client built from the
    // old address after the faster one has already adopted and cleared -- so
    // the stamp is what makes that harmless: a client from a previous
    // generation is never handed out, whenever it arrived.
    remotes: Mutex<HashMap<String, (u64, Arc<Remote>)>>,
    // cas_path -> instance, primed by builds that declare their instance and
    // persisted so an Xcode ⌘B build (which declares none) still routes after
    // a proxy restart. See proxy_proto for why the fallback exists.
    path_instance: Mutex<HashMap<String, String>>,
    // cas_path -> every instance that has declared it, persisted in the same
    // registry. A store is shared (Xcode's default one by every project on the
    // machine), and its size limit is the smallest any of them set.
    path_instances: Mutex<HashMap<String, BTreeSet<String>>>,
    // cas_path -> when a build last used it, persisted beside the registry (see
    // `forget_unused_paths`). Taken after `path_instance` and `path_instances`.
    path_uses: Mutex<HashMap<String, PathUse>>,
    path_use_revision: AtomicU64,
    registry_path: Option<PathBuf>,
    // instance -> what `tuist setup cache` recorded for it: the project's trunk,
    // the CI job's branch, and the upload policy. Not the checkout: nothing about
    // a publish is read from a working copy, which is what stops a moved,
    // renamed or duplicated one mis-attributing a build. Nothing branch-specific
    // enters a build setting either, which could pollute the compile cache key.
    instance_sources: Mutex<HashMap<String, RegisteredSource>>,
    // Instances a build has touched since this proxy started; bounds trunk
    // ingestion to projects actually in use (see `instance_active`).
    active_instances: Mutex<HashSet<String>>,
    // instance -> the last context read from the registry, refreshed when the
    // file is replaced or on a short TTL, so per-publish tagging is a cache hit
    // rather than a file read.
    source_cache: Mutex<HashMap<String, SourceContext>>,
    paths: Mutex<HashMap<String, &'static PathState>>,
    // Store opens, prunes and releases, and spool file operations, still
    // running. See `report_stalled_store_work`.
    stalls: &'static StoreStalls,
    // How many connections are being handled. See `serve`.
    requests: RequestLimit,
    request_revision: AtomicU64,
    last_request_ms: AtomicU64,
    // A drained maintenance pass authorizes exit only until the next connection.
    upgrade_revision: AtomicU64,
    publisher: Prefetcher,
    // Deletes the spool records of projects that do not upload, off the request
    // that handed them over. Items are record paths.
    spool_cleaner: Prefetcher,
    // The first decision about each accepted record, until it is on disk.
    spool_ledger: SpoolLedger,
    // Whether a build's put waits for its upload; see `publish_and_wait`.
    upload_wait: UploadWaitBreaker,
    // Resolves/publishes that arrived with no declared instance and no primed
    // registry mapping. They answer a silent miss by design (an unprimed ⌘B
    // build must degrade, not fail) — but a MISCONFIGURED build looks exactly
    // the same, so the count is logged (first occurrence, then every 1000th)
    // and surfaced in the stats line. A whole benchmark ran cache-less for a
    // day because this path had no visibility.
    unprimed: AtomicU64,
    // Requests whose declared instance is not an `account/project` handle; see
    // `accept_declared_instance`. Logged like `unprimed`.
    malformed_instances: AtomicU64,
    // Background materializer for demand-path resolves: a RESOLVE from a
    // compiler answers with the value digest right after the action lookup
    // and this pool fetches + stores the graph. Kept OFF the wavefront path —
    // read-ahead workers materialize inline, which naturally bounds how much
    // fetched-but-unstored data sits in memory. Items are 8-byte job ids into
    // `materialize_jobs`.
    materializer: Prefetcher,
    // Bulk content warming straight from a freshly fetched snapshot, on its
    // own small pool so demand-priority materialization is never queued
    // behind it. Purely opportunistic: demand resolves answer from the
    // snapshot regardless and their loads self-heal per object.
    prematerializer: Prefetcher,
    materialize_jobs: Mutex<HashMap<u64, MaterializeJob>>,
    blob_reads: SharedBlobReads,
    job_counter: AtomicU64,
    // instance -> action-cache snapshot lifecycle. Kicked off in the
    // background on an instance's first resolve; while it is in flight (or
    // when the server has none) resolves use the per-key path.
    snapshots: Mutex<HashMap<String, SnapshotState>>,
    // When we last said a refresh was held off for a busy machine (see
    // `log_busy`).
    busy_logged_at: Mutex<Option<Instant>>,
    // cas_path -> when `bound_store` last measured it.
    store_bound_checked: Mutex<HashMap<String, Instant>>,

    // Keys answered by a per-key lookup while a snapshot was Ready: they fell
    // out of the server's size-capped wire view, which ranks by version — a
    // rank publish-dedup never refreshes, so a project's stable keys decay
    // out of the view and every cold machine pays a WAN round trip per key
    // (measured 165 of 10,676 resolves snapshot-served on a fresh index).
    // Re-publishing the fetched manifest bumps the entry back into the view,
    // so each cold build heals the view for the next machine. Drained a batch
    // per maintenance tick; deduped for the proxy's lifetime; the server damps
    // identical re-publishes of entries fresher than a day, so a fleet of
    // cold machines cannot stampede version bumps.
    view_refresh: Mutex<VecDeque<ViewRefresh>>,
    view_refreshed: Mutex<HashSet<RefreshKey>>,
    // Instances already reported as serving per key because their snapshot aged
    // out; see `note_stale_snapshot`. One line per instance, not per resolve.
    stale_snapshot_logged: Mutex<HashSet<String>>,

    // instance -> demand-fetch coalescer, created on first demand miss. Groups
    // concurrent OP_FETCH_OBJECT blob reads into shared BatchReadBlobs calls.
    demand_coalescers: Mutex<HashMap<String, Arc<DemandCoalescer>>>,

    // Per-node transfer analytics, written to cas_analytics.db for parity with
    // the Swift `CASAnalyticsDatabase`. `None` when no analytics path was configured.
    analytics: Option<crate::analytics::Analytics>,
}

impl Proxy {
    pub fn new(
        grpc_url: String,
        tokens: Arc<TokenProvider>,
        upstream_plugin: String,
        registry_path: Option<PathBuf>,
        analytics: Option<crate::analytics::Analytics>,
    ) -> &'static Proxy {
        let (path_instance, path_instances) = registry_path
            .as_deref()
            .map(load_registry)
            .unwrap_or_default();
        let path_uses = registry_path
            .as_deref()
            .map(|path| load_path_uses(&uses_path_for(path)))
            .unwrap_or_default();
        let proxy: &'static Proxy = Box::leak(Box::new(Proxy {
            grpc_url: RwLock::new(grpc_url),
            endpoint_resolved_at_ms: AtomicU64::new(0),
            endpoint_generation: AtomicU64::new(0),
            endpoint_candidate: Mutex::new(None),
            tokens,
            project_tokens: Mutex::new(HashMap::new()),
            upstream_plugin,
            epoch: Instant::now(),
            remotes: Mutex::new(HashMap::new()),
            path_instance: Mutex::new(path_instance),
            path_instances: Mutex::new(path_instances),
            path_uses: Mutex::new(path_uses),
            path_use_revision: AtomicU64::new(1),
            instance_sources: Mutex::new(
                registry_path
                    .as_deref()
                    .and_then(|path| load_sources(&sources_path_for(path)))
                    .unwrap_or_default(),
            ),
            source_cache: Mutex::new(HashMap::new()),
            registry_path,
            paths: Mutex::new(HashMap::new()),
            stalls: Box::leak(Box::new(StoreStalls::new())),
            requests: RequestLimit::new(MAX_CONCURRENT_REQUESTS),
            request_revision: AtomicU64::new(1),
            last_request_ms: AtomicU64::new(0),
            upgrade_revision: AtomicU64::new(0),
            publisher: Prefetcher::new(),
            spool_cleaner: Prefetcher::new(),
            spool_ledger: SpoolLedger::default(),
            upload_wait: UploadWaitBreaker::default(),
            materializer: Prefetcher::new(),
            prematerializer: Prefetcher::new(),
            materialize_jobs: Mutex::new(HashMap::new()),
            blob_reads: SharedBlobReads::default(),
            job_counter: AtomicU64::new(0),
            snapshots: Mutex::new(HashMap::new()),
            busy_logged_at: Mutex::new(None),
            store_bound_checked: Mutex::new(HashMap::new()),
            unprimed: AtomicU64::new(0),
            malformed_instances: AtomicU64::new(0),
            view_refresh: Mutex::new(VecDeque::new()),
            view_refreshed: Mutex::new(HashSet::new()),
            stale_snapshot_logged: Mutex::new(HashSet::new()),
            demand_coalescers: Mutex::new(HashMap::new()),
            active_instances: Mutex::new(HashSet::new()),
            analytics,
        }));
        let proxy_addr = proxy as *const Proxy as usize;
        proxy.publisher.configure(8, move |item| {
            let proxy = unsafe { &*(proxy_addr as *const Proxy) };
            proxy.publish_item(&item);
        });
        proxy.spool_cleaner.configure(1, move |item| {
            let proxy = unsafe { &*(proxy_addr as *const Proxy) };
            proxy.clean_spooled(&String::from_utf8_lossy(&item));
        });
        // Demand jobs arrive at the build engine's serial rate, so a small
        // pool keeps up; the wavefront's bulk work does not flow through here.
        proxy.materializer.configure(16, move |item| {
            let proxy = unsafe { &*(proxy_addr as *const Proxy) };
            proxy.materialize_job(&item);
        });
        proxy.prematerializer.configure(8, move |item| {
            let proxy = unsafe { &*(proxy_addr as *const Proxy) };
            proxy.materialize_job(&item);
        });
        proxy
    }

    // Providers outlive endpoint-bound remotes and are shared even when first
    // requests race to construct separate clients for the same project.
    fn tokens_for(&self, instance: &str) -> Arc<TokenProvider> {
        self.project_tokens
            .lock()
            .unwrap()
            .entry(instance.to_string())
            .or_insert_with(|| self.tokens.for_instance(instance))
            .clone()
    }

    /// The REAPI client for an instance, created and cached on first use.
    ///
    /// `instance` is the `account/project` full handle used to key the client
    /// map (two accounts may own like-named projects). The REAPI `instance_name`
    /// itself is the project segment only; the account rides on the bearer token
    /// and Kura assembles the authz identifier as `{tenant}/{instance_name}`.
    fn remote_for(&self, instance: &str) -> Arc<Remote> {
        if let Some(remote) = self.current_remote(instance) {
            return remote;
        }
        // First sight of this instance. On a proxy whose registry was empty at
        // startup this is the first moment anything is known to serve, so the
        // maintenance sweep has had nothing to resolve for and the endpoint is
        // still the one this process was launched with -- which may be a region
        // the account has since left. Resolved before a client is bound to it,
        // not after the client has started missing. The lock above is released;
        // adopting a moved endpoint takes it.
        self.ensure_endpoint_fresh(instance);

        if let Some(remote) = self.current_remote(instance) {
            return remote;
        }

        // Sampled before the address, never after. An adoption landing between
        // these two reads can then only leave the stamp behind the address,
        // which publishes a client that is ignored and rebuilt; sampling the
        // other way round would stamp the new generation onto a client dialled
        // at the old address, which is the one outcome that must not happen.
        // Neither lock is held across the other: adoption takes the address
        // then the map, so this must never take the map then the address.
        let generation = self.endpoint_generation.load(Ordering::Acquire);
        let grpc_url = self.grpc_url.read().unwrap().clone();

        let remote = Remote::new(
            RemoteConfig {
                grpc_url,
                instance: reapi::reapi_instance(instance).to_string(),
            },
            self.tokens_for(instance),
        );
        if let Some(parent) = self.registry_path.as_deref().and_then(Path::parent) {
            remote.enable_chunk_cache(parent.join("download-chunks-v1"), instance);
        }

        self.remotes
            .lock()
            .unwrap()
            .insert(instance.to_string(), (generation, remote.clone()));

        remote
    }

    /// The instance's client, if one was built against the endpoint currently
    /// in force. A client from an earlier generation is not one of this
    /// account's clients any more; it is bound to a region it has left.
    fn current_remote(&self, instance: &str) -> Option<Arc<Remote>> {
        let generation = self.endpoint_generation.load(Ordering::Acquire);

        self.remotes
            .lock()
            .unwrap()
            .get(instance)
            .and_then(|(built_at, remote)| (*built_at == generation).then(|| remote.clone()))
    }

    /// The instance a connection routes to. A declared (non-empty) instance is
    /// authoritative and primes the cas_path mapping for later ⌘B builds; an
    /// empty one falls back to whatever a prior build primed. `None` means an
    /// unprimed ⌘B build: the caller degrades it to a miss.
    fn resolve_instance(&self, cas_path: &str, declared: &str) -> Option<String> {
        let now = unix_seconds();
        let instance = if !declared.is_empty() {
            let mut map = self.path_instance.lock().unwrap();
            let mut known = self.path_instances.lock().unwrap();
            let mut uses = self.path_uses.lock().unwrap();
            let revision = self.path_use_revision.fetch_add(1, Ordering::Relaxed);
            note_use(&mut uses, cas_path, now, revision);
            let rerouted = map.get(cas_path).map(String::as_str) != Some(declared);
            if rerouted {
                map.insert(cas_path.to_string(), declared.to_string());
            }
            let newly_known = known
                .entry(cas_path.to_string())
                .or_default()
                .insert(declared.to_string());
            if rerouted || newly_known {
                self.persist_registry(&map, &known, &mut uses);
            }
            Some(declared.to_string())
        } else {
            let map = self.path_instance.lock().unwrap();
            let instance = map.get(cas_path).cloned();
            if instance.is_some() {
                let revision = self.path_use_revision.fetch_add(1, Ordering::Relaxed);
                note_use(&mut self.path_uses.lock().unwrap(), cas_path, now, revision);
            }
            instance
        };
        // Every caller of this is real build traffic (a resolve, a demand fetch,
        // a publish), and nothing else reaches it — the startup prefetch does
        // not. So this is the seam where "a project is being built on this
        // machine" is known, which is what bounds trunk ingestion (see
        // `instance_active`).
        if let Some(instance) = &instance {
            // `insert` reports the transition, and the guard is dropped before
            // the hook: what it kicks off takes locks of its own.
            let newly_active = self
                .active_instances
                .lock()
                .unwrap()
                .insert(instance.clone());
            if newly_active {
                self.ingest_on_activation(instance);
            }
        }
        instance
    }

    /// Ingests the trunk closure of an instance that has just become active but
    /// whose snapshot arrived before it did.
    ///
    /// The startup prefetch warms under the node budget by design: nothing is
    /// active that early, and that is exactly what stops a restart from pulling
    /// the closure of every project the registry has ever seen. But the budget
    /// then sticks. The snapshot is Ready, nothing re-materializes it, and the
    /// first build after a restart — the build the prefetch exists to help —
    /// would wait out SNAPSHOT_FULL_INTERVAL for the closure it was meant to
    /// have. So the same signal that bounds the fan-out lifts the budget, for
    /// this one instance, the moment it stops being a guess.
    ///
    /// Reachable once per instance per proxy lifetime. It no-ops unless a
    /// snapshot is already Ready: an instance whose snapshot lands after the
    /// build (the on-demand path) is materialized with the instance already
    /// active and needs nothing here.
    fn ingest_on_activation(&self, instance: &str) {
        if self.snapshot_ready(instance).is_none() {
            return;
        }
        let proxy: &'static Proxy = unsafe { &*(self as *const Proxy) };
        let instance = instance.to_string();
        // Off-thread: this runs from a resolve, and `resolve_trunk` can fork git.
        std::thread::spawn(move || {
            if prefetch_mode() != PrefetchMode::Full || proxy.resolve_trunk(&instance).is_none() {
                return;
            }
            let Some(snapshot) = proxy.snapshot_ready(&instance) else {
                return;
            };
            crate::log_line(&format!(
                "ingesting {instance}'s trunk closure: prefetched before any build, so it warmed under the node budget"
            ));
            proxy.prematerialize_snapshot(&instance, &snapshot);
        });
    }

    /// Whether this instance's project allows uploading.
    ///
    /// Read here rather than trusted from the client, because the client cannot
    /// speak for the whole build. The plugin's own check sees a compiler option,
    /// which reaches Swift; swift-build's Clang caching runs against a CAS
    /// created with a plugin path and no options, so that lane defaults to
    /// uploading and would publish straight through an explicit opt-out. Every
    /// publication passes through here, from either lane and from the sweeper,
    /// so this is the one place the project's answer can be made to hold.
    fn upload_enabled(&self, instance: &str) -> bool {
        self.source_context(instance).upload
    }

    /// Whether a build for this instance has touched this proxy since it
    /// started. Trunk ingestion is gated on it, because the registry accumulates
    /// every project ever built on the machine: without this, one proxy restart
    /// would fan out and pull the full trunk closure of all of them (GBs) for
    /// projects the developer may not have opened in months. In-memory on
    /// purpose — a fresh proxy ingests nothing until you actually build, which
    /// is the conservative direction.
    ///
    /// It gates the budget rather than the warm, so a prefetched-but-inactive
    /// instance still warms its newest nodes; `ingest_on_activation` is what
    /// lifts the budget once the guess resolves into a real build.
    fn instance_active(&self, instance: &str) -> bool {
        self.active_instances.lock().unwrap().contains(instance)
    }

    /// Forgets every registered path whose store directory is gone, or that no
    /// build has used for REGISTRY_FORGET_AFTER and whose spool holds no
    /// publications, and writes the uses that have moved past
    /// PATH_USE_RECORD_INTERVAL. Runs at startup, before
    /// `prefetch_known_snapshots`, and from the maintenance loop.
    ///
    /// A path is forgotten with every instance that declared it, so a store in
    /// use keeps each sharing project's limit. The sources registry is left
    /// alone: a build registers its path again, but only `tuist setup cache`
    /// records a project's policy.
    pub fn forget_unused_paths(&self) {
        let now = unix_seconds();
        let unused = self
            .observe_paths()
            .into_iter()
            .filter_map(|(cas_path, path_use)| {
                let gone = cas_dir_missing(&cas_path);
                let unused_for =
                    Duration::from_secs(path_use.map_or(0, |path_use| now.saturating_sub(path_use.at)));
                // A spool is swept and drained only through its path's routing.
                (should_forget(unused_for, gone) && spool_records(&cas_path) == 0).then(|| {
                    let reason = if gone {
                        "its store directory is gone".to_string()
                    } else {
                        format!("unused for {} days", unused_for.as_secs() / 86_400)
                    };
                    (cas_path, path_use, reason)
                })
            })
            .collect();
        self.forget_paths(unused, now);
    }

    /// Every registered path with the use recorded for it now.
    fn observe_paths(&self) -> Vec<(String, Option<PathUse>)> {
        let routing = self.path_instance.lock().unwrap();
        let known = self.path_instances.lock().unwrap();
        let uses = self.path_uses.lock().unwrap();
        known
            .keys()
            .chain(routing.keys())
            .collect::<BTreeSet<_>>()
            .into_iter()
            .map(|cas_path| (cas_path.clone(), uses.get(cas_path).copied()))
            .collect()
    }

    /// Forgets each path observed unused, unless a build has used it since it
    /// was observed, and releases the handle on each forgotten store the proxy
    /// holds open.
    fn forget_paths(&self, unused: Vec<(String, Option<PathUse>, String)>, now: u64) {
        let mut forgotten = Vec::new();
        {
            let mut routing = self.path_instance.lock().unwrap();
            let mut known = self.path_instances.lock().unwrap();
            let mut uses = self.path_uses.lock().unwrap();
            for (cas_path, observed, reason) in unused {
                let current = uses.get(&cas_path).map(|path_use| path_use.revision);
                if current != observed.map(|path_use| path_use.revision) {
                    continue;
                }
                routing.remove(&cas_path);
                known.remove(&cas_path);
                uses.remove(&cas_path);
                crate::log_line(&format!("registry forgot {cas_path}: {reason}"));
                forgotten.push(cas_path);
            }
            // A path with no recorded use starts its clock now.
            for cas_path in known.keys().chain(routing.keys()) {
                uses.entry(cas_path.clone()).or_insert(PathUse {
                    at: now,
                    recorded: 0,
                    revision: 0,
                });
            }
            if !forgotten.is_empty() || uses.values().any(PathUse::needs_recording) {
                self.persist_registry(&routing, &known, &mut uses);
            }
        }
        for cas_path in forgotten {
            let state = self.paths.lock().unwrap().get(&cas_path).copied();
            // Its spool is empty, or it would not have been forgotten. A store
            // still materializing is released by `reclaim_idle` once that ends.
            if let Some(state) = state {
                state.start_release("the registry forgot it".into(), || self.warming(&cas_path));
            }
        }
    }

    /// Writes one `cas_path\tinstance` line per instance that has declared a
    /// path, with each path's routing instance after its others (see
    /// `load_registry`), and each path's last use beside it (see
    /// `load_path_uses`). Callers hold the `path_instance` lock, which is what
    /// keeps two writes from sharing a staged file.
    fn persist_registry(
        &self,
        routing: &HashMap<String, String>,
        known: &HashMap<String, BTreeSet<String>>,
        uses: &mut HashMap<String, PathUse>,
    ) {
        let Some(path) = &self.registry_path else {
            return;
        };
        let mut body = String::new();
        let mut line = |cas_path: &str, instance: &str| {
            if !cas_path.contains(['\t', '\n']) && !instance.contains(['\t', '\n']) {
                body.push_str(cas_path);
                body.push('\t');
                body.push_str(instance);
                body.push('\n');
            }
        };
        for (cas_path, instances) in known {
            let routed = routing.get(cas_path);
            for instance in instances.iter().filter(|instance| Some(*instance) != routed) {
                line(cas_path, instance);
            }
        }
        for (cas_path, instance) in routing {
            line(cas_path, instance);
        }
        uses.retain(|cas_path, _| known.contains_key(cas_path) || routing.contains_key(cas_path));
        let mut used = String::new();
        for (cas_path, path_use) in uses.iter() {
            if !cas_path.contains(['\t', '\n']) {
                used.push_str(&format!("{cas_path}\t{}\n", path_use.at));
            }
        }
        if replace_file(path, &body).is_ok() && replace_file(&uses_path_for(path), &used).is_ok() {
            for path_use in uses.values_mut() {
                path_use.recorded = path_use.at;
            }
        }
    }

    /// Returns the path's state, registering it on first sight. Never waits for
    /// the store to open: a path is registered with no handle, and the first
    /// open runs on a `cas-reopen` thread like any reopen (see
    /// `check_generation`), so until it returns the path answers as out of
    /// service. An open can block indefinitely and cannot be cancelled, so no
    /// request waits for one. Callers that can wait use `await_service`.
    ///
    /// Registration is ATOMIC, and the handle is opened only by the thread that
    /// holds the path's claim, so a path never has more than one live handle.
    /// It has to be. An llcas store rotates its generation chain only as its
    /// LAST handle closes, which is what `PathState::prune_ondisk` relies on to
    /// bound the store, so a single orphaned handle keeps the chain live and
    /// silently turns every later prune into a no-op that reports success.
    /// Opening before inserting let concurrent first requests each open one
    /// and leave all but the last permanently open (16 concurrent registrations
    /// produced 16 handles, after which a 24 MiB store would not rotate against
    /// a 1 MiB limit).
    fn path_state(&self, cas_path: &str) -> Result<&'static PathState, String> {
        self.path_state_opening_with(cas_path, || {
            Box::new(|up: &'static Upstream, path: &str| unsafe { open_cas(up, path) })
        })
    }

    /// `path_state`, opening a newly registered store through `open`.
    fn path_state_opening_with(
        &self,
        cas_path: &str,
        open: impl FnOnce() -> OpenCas,
    ) -> Result<&'static PathState, String> {
        if let Some(state) = self.paths.lock().unwrap().get(cas_path) {
            return Ok(state);
        }
        // The open would create the directory, and a request for one that is
        // gone registers nothing.
        if cas_dir_missing(cas_path) {
            return Err(format!("{cas_path} does not exist"));
        }
        // The open chooses again. Failing here answers the request with the
        // reason, which the build reports, instead of a plain miss.
        store_library(cas_path, &self.upstream_plugin)?;
        let state = {
            let mut paths = self.paths.lock().unwrap();
            if let Some(winner) = paths.get(cas_path).copied() {
                return Ok(winner);
            }
            let state: &'static PathState = Box::leak(Box::new(PathState::new(
                self.upstream_plugin.clone(),
                open(),
                None,
                cas_path,
                self.epoch.elapsed().as_millis() as u64,
                self.stalls,
            )));
            paths.insert(cas_path.to_string(), state);
            state
        };
        // Starts the first open.
        self.check_generation(state);
        Ok(state)
    }

    /// Serves one RESOLVE: answer from the resolved map, else read-through
    /// (manifest + batched fetch of globally-missing blobs + local store).
    ///
    /// Every resolve is issued by a compiler over the unix socket and runs on
    /// swift-build's SERIAL task-setup path — the llbuild engine thread that
    /// schedules every task in the build — so it answers right after the
    /// action lookup (or straight from the snapshot) and leaves graph
    /// materialization to the background pools; a demand load that outruns
    /// them self-heals through OP_FETCH_OBJECT.
    fn resolve(
        &self,
        remote: &Arc<Remote>,
        instance: &str,
        state: &'static PathState,
        key: &[u8],
        snapshot: Option<&Snapshot>,
    ) -> Result<Option<Vec<u8>>, String> {
        state.stats_resolves.fetch_add(1, Ordering::Relaxed);
        state
            .last_used
            .store(self.epoch.elapsed().as_millis() as u64, Ordering::Relaxed);
        // Drop stale marks if the on-disk CAS was wiped and recreated. This runs
        // before the fast path and before resolve_uncached's manifest filter, so
        // an uncached/changed key or a parallel build can't trust known_local
        // marks for a store that no longer exists (which would skip re-fetching
        // wiped nodes and hand back a value whose graph is missing on disk). A
        // store whose open has run past `OPEN_WAIT` answers a miss.
        if !self.check_generation_awaiting_open(state) {
            state.stats_reopen_misses.fetch_add(1, Ordering::Relaxed);
            return Ok(None);
        }
        // Fast path, outside single-flight so the presence load never
        // serializes other keys: serve a cached Hit only after confirming its
        // value object is still on disk. A long-lived proxy keeps Hits in memory
        // across builds, but a wiped DerivedData removes the value graph; serving
        // the stale Hit then fails the compiler with `missing object`. On absence
        // the path's stale caches are dropped and we re-resolve below.
        // Registered fetch instructions let us return the same candidate
        // without another action lookup. The plugin still checks readiness
        // before turning it into a compiler hit.
        let retry_prepare = std::cell::Cell::new(false);
        match fast_path(
            &state.resolved,
            key,
            |value| {
                let available = state.resolved_value_available(value);
                retry_prepare
                    .set(!available && state.failed_prepares.lock().unwrap().contains(value));
                available
            },
            || {
                // An unavailable remote graph is not evidence the local store
                // changed: keep other actions' presence marks and write fences.
                if !retry_prepare.get() {
                    state.invalidate();
                }
            },
        ) {
            FastPath::Hit(value) => return Ok(Some(value)),
            FastPath::Miss => return Ok(None),
            FastPath::Resolve => {}
        }
        // Snapshot path: the instance's complete action-cache map answers the
        // key with its full manifest locally — no remote lookup at all, cold
        // machine or not. Deliberately outside single-flight: there is no
        // remote call to deduplicate, commit/pending registration are
        // idempotent, and a raced duplicate materialize job no-ops against
        // `is_local`. Keys the snapshot lacks (published after it was taken,
        // or genuinely absent) fall through to the per-key path below.
        // A failed preparation must refresh metadata from the remote once,
        // not immediately recommit the same snapshot candidate.
        if let Some(snapshot) = snapshot.filter(|_| !retry_prepare.get()) {
            use sha2::{Digest, Sha256};
            let key_hash: [u8; 32] = Sha256::digest(key).into();
            if let Some(manifest) = snapshot.manifest(&key_hash).filter(|manifest| {
                // Negative entries can outlive the resolved key's candidate.
                // A retained root failure still invalidates this snapshot row.
                manifest.first().is_none_or(|entry| {
                    !state.failed_prepares.lock().unwrap().contains(&entry.llcas_digest)
                })
            }) {
                state.stats_snapshot_hits.fetch_add(1, Ordering::Relaxed);
                let observed = state.gen_counter.load(Ordering::SeqCst);
                return self.commit_and_materialize(remote, state, key, manifest, observed);
            }
        }
        // Single-flight: wait out a concurrent resolve of the same key.
        {
            let mut inflight = state.inflight.lock().unwrap();
            loop {
                // Re-peek: clone under the map lock, probe outside it. A Hit
                // here was usually just materialized by the winning resolver
                // (or a local publish) — but `resolved` also survives
                // invalidation now (see `invalidate`), so a waiter can wake
                // across a prune/wipe and find a pre-invalidation entry.
                // Verify presence before serving; on absence fall through and
                // resolve it ourselves.
                let peeked = match state.resolved.lock().unwrap().get(key) {
                    Some(Resolution::Hit(value) | Resolution::Candidate(value)) => Some(value.clone()),
                    // A fresh miss answers without a round-trip; a stale one
                    // falls through to re-resolve so a key published later
                    // (by another machine) can still land.
                    Some(Resolution::Miss(at)) if at.elapsed() < NEGATIVE_TTL => return Ok(None),
                    _ => None,
                };
                if let Some(value) = peeked {
                    // Do not walk a failed root's full closure under the
                    // path-wide single-flight mutex. The fast path already
                    // attempts verified local recovery outside that lock.
                    if !state.failed_prepares.lock().unwrap().contains(&value)
                        && (state.load_present(&value) || state.fetchable(&value))
                    {
                        return Ok(Some(value));
                    }
                }
                if !inflight.contains(key) {
                    inflight.insert(key.to_vec());
                    break;
                }
                inflight = state.inflight_cvar.wait(inflight).unwrap();
            }
        }
        // Re-check the generation now that we hold the single-flight slot: a wipe
        // during the wait must be caught before resolve_uncached trusts
        // known_local. `observed` is snapshotted here so the write guard drops
        // this resolve's marks if a wipe/prune advances the counter mid-resolve.
        let outcome = if self.check_generation(state) {
            let observed = state.gen_counter.load(Ordering::SeqCst);
            self.resolve_uncached(remote, instance, state, key, observed, snapshot.is_some())
        } else {
            state.stats_reopen_misses.fetch_add(1, Ordering::Relaxed);
            Ok(None)
        };
        {
            let mut inflight = state.inflight.lock().unwrap();
            inflight.remove(key);
            state.inflight_cvar.notify_all();
        }
        outcome
    }

    fn resolve_uncached(
        &self,
        remote: &Arc<Remote>,
        instance: &str,
        state: &'static PathState,
        key: &[u8],
        observed: u64,
        snapshot_ready: bool,
    ) -> Result<Option<Vec<u8>>, String> {
        // A remote that is not answering lookups is a miss, but not one to
        // remember: the key may well be there once the remote is back. Answered
        // as a plain miss rather than an error, because the build reports every
        // errored lookup and this one never reached the remote.
        if remote.skip_lookup() {
            return Ok(None);
        }
        let op_start = Instant::now();
        let phase = Instant::now();
        let manifest = match remote.get_action(key)? {
            Some(manifest) if !manifest.is_empty() => manifest,
            _ => {
                // A local compiler may have published (and locally stored) this
                // key between our get_action miss and now; the publisher pool
                // runs outside this resolve's single-flight guard. Never clobber
                // that Some with a negative entry, or the long-lived proxy would
                // answer misses for a key it can actually serve. Prefer the
                // freshly-published value if present.
                {
                    let mut resolved = state.resolved.lock().unwrap();
                    if let Some(Resolution::Hit(value)) = resolved.get(key) {
                        if !state.failed_prepares.lock().unwrap().contains(value) {
                            return Ok(Some(value.clone()));
                        }
                    }
                    resolved.insert(key.to_vec(), Resolution::Miss(Instant::now()));
                }
                state.stats_misses.fetch_add(1, Ordering::Relaxed);
                if let Some(analytics) = &self.analytics {
                    analytics.record_keyvalue(
                        key,
                        "read",
                        crate::analytics::millis(op_start.elapsed()),
                    );
                }
                return Ok(None);
            }
        };
        state.stats_remote_hits.fetch_add(1, Ordering::Relaxed);
        // A per-key hit with a Ready snapshot means this key exists remotely
        // but fell out of the snapshot's size-capped view; queue its manifest
        // for a background re-publish so it ranks back in for the next cold
        // machine. Without a snapshot, per-key is just the normal path and
        // says nothing about view membership.
        if snapshot_ready {
            self.queue_view_refresh(remote, instance, key, &manifest);
        }
        let action_ms = phase.elapsed().as_millis() as u64;
        state.ms_action.fetch_add(action_ms, Ordering::Relaxed);

        if let Some(analytics) = &self.analytics {
            analytics.record_keyvalue(key, "read", crate::analytics::millis(op_start.elapsed()));
        }
        self.commit_and_materialize(remote, state, key, manifest, observed)
    }

    /// Registers the complete graph before returning a remote candidate. Local
    /// task-setup probes never wait for downloads; the plugin's global query
    /// prepares the guarded root before advertising a compiler hit. Both the
    /// per-key lookup and snapshot path use this same registration order.
    fn commit_and_materialize(
        &self,
        remote: &Arc<Remote>,
        state: &'static PathState,
        key: &[u8],
        manifest: Vec<ManifestEntry>,
        observed: u64,
    ) -> Result<Option<Vec<u8>>, String> {
        let value = manifest[0].llcas_digest.clone();
        // A prune or wipe that advanced the generation while the manifest was
        // fetched dropped this path's local marks. Nothing below reads the
        // store, so once it serves the manifest is registered against the
        // current generation rather than answered as a miss.
        let mut observed = observed;
        while !committable(observed, state.gen_counter.load(Ordering::SeqCst)) {
            if !self.check_generation(state) {
                return Ok(None);
            }
            observed = state.gen_counter.load(Ordering::SeqCst);
        }
        // Register the complete graph atomically before exposing a candidate.
        // Global queries may prepare it immediately; local-only probes must
        // still return a miss until the full graph is available locally.
        {
            let mut resolved = state.resolved.lock().unwrap();
            if !committable(observed, state.gen_counter.load(Ordering::SeqCst)) {
                return Ok(None);
            }
            state.failed_prepares.lock().unwrap().remove(&value);
            let mut withheld = state.withheld_roots.lock().unwrap();
            let mut pending = state.pending_objects.lock().unwrap();
            withheld.insert(
                value.clone(),
                manifest
                    .iter()
                    .skip(1)
                    .map(|entry| entry.llcas_digest.clone())
                    .collect(),
            );
            for entry in &manifest {
                pending
                    .entry(entry.llcas_digest.clone())
                    .or_insert_with(|| PendingFetch {
                        blob: entry.blob.clone(),
                        contents: entry.contents.clone(),
                    });
            }
            resolved.insert(key.to_vec(), Resolution::Candidate(value.clone()));
        }
        self.enqueue_materialize(state, remote, manifest, observed);
        Ok(Some(value))
    }

    /// Fetches and locally stores every node of `manifest` the on-disk CAS is
    /// missing. Each node's fetch instructions stay registered afterwards with
    /// their inlined bytes dropped (blob digest only): the build system prunes
    /// the on-disk CAS several times per build, and a pruned object under an
    /// already-served Hit must remain producible on demand — clang FAILS THE
    /// BUILD on a missing object, it does not recompile. Blob-level problems
    /// (a node absent on the server, a decode failure) skip that node; a
    /// transport error aborts and leaves the remaining instructions intact.
    fn materialize_manifest(
        &self,
        remote: &Remote,
        state: &'static PathState,
        manifest: &[ManifestEntry],
        observed: u64,
    ) -> Result<(), String> {
        let phase = Instant::now();
        let missing: Vec<&ManifestEntry> = manifest
            .iter()
            .filter(|entry| !self.is_local(state, observed, &entry.llcas_digest))
            .collect();
        state
            .ms_filter
            .fetch_add(phase.elapsed().as_millis() as u64, Ordering::Relaxed);
        // Nodes already on disk keep their instructions too, but shed any
        // inlined bytes — the digest-only form is what bounds this map's
        // memory (the bytes live in the local CAS now; a re-fetch after a
        // prune goes to the remote by blob digest).
        {
            let missing_set: HashSet<&[u8]> = missing
                .iter()
                .map(|entry| entry.llcas_digest.as_slice())
                .collect();
            let mut pending = state.pending_objects.lock().unwrap();
            for entry in manifest {
                if !missing_set.contains(entry.llcas_digest.as_slice()) {
                    if let Some(instruction) = pending.get_mut(&entry.llcas_digest) {
                        instruction.contents = None;
                    }
                }
            }
        }
        if !missing.is_empty() {
            let root_digest = manifest.first().map(|entry| entry.llcas_digest.clone());
            let is_root = |entry: &ManifestEntry| Some(&entry.llcas_digest) == root_digest.as_ref();
            // Whether the root is ours to publish at all. A root already present
            // locally is not in `missing`, and its absence from the loop is not a
            // withheld closure.
            let root_pending = missing.iter().any(|entry| is_root(entry));
            // The withhold goes in FIRST, before anything that can fail, and is
            // narrowed or dropped only once the pass has actually decided.
            //
            // Recording it at the end instead left the hazard wide open on every
            // error path: `batch_read_after_action_result` and `store_node` both
            // `?`-return, and `commit_and_materialize` has already registered
            // this root's instruction WITH its inlined bytes. An early return
            // therefore left an instruction that produces the root and no record
            // saying it must not be produced, which is the exact bug this guard
            // exists to close.
            //
            // Owed is every other node this pass is responsible for fetching, so
            // the claim starts as strong as it can be and only weakens on
            // evidence. A pessimistic set costs a repair pass that mostly
            // short-circuits on `load_present`, never correctness.
            if root_pending {
                if let Some(root) = &root_digest {
                    let owed: Vec<Vec<u8>> = missing
                        .iter()
                        .filter(|entry| !is_root(entry))
                        .map(|entry| entry.llcas_digest.clone())
                        .collect();
                    state
                        .withheld_roots
                        .lock()
                        .unwrap()
                        .insert(root.clone(), owed);
                }
            }
            // Blobs the server inlined into the GetActionResult response (see
            // reapi::ManifestEntry::contents) need no second round-trip;
            // batch-read only the remainder (older kura, or a value graph the
            // server's response budget could not fully afford). One batch per
            // resolve: the server parallelizes blob reads internally, so
            // client-side fragmentation only multiplies per-RPC overhead
            // (measured: 6-way splitting of ~23-blob sets pinned per-resolve
            // latency at per-RPC cost times groups).
            let phase = Instant::now();
            let digests: Vec<_> = missing
                .iter()
                .filter(|entry| entry.contents.is_none())
                .map(|entry| entry.blob.clone())
                .collect();
            let contents = if digests.is_empty() {
                HashMap::new()
            } else {
                self.read_materialization_blobs(remote, &digests)?
            };
            let fetch_elapsed = phase.elapsed();
            state
                .ms_fetch
                .fetch_add(fetch_elapsed.as_millis() as u64, Ordering::Relaxed);
            // TEMP diagnostics: per-resolve batch shape + per-leg wall time, to
            // attribute where in-build fetch latency goes (size tail vs uniform
            // slowdown). Gated so normal runs stay quiet.
            if std::env::var_os("TUIST_CAS_LOG_RESOLVES").is_some() {
                let bytes: i64 = digests.iter().map(|digest| digest.size_bytes).sum();
                crate::log_line(&format!(
                    "materialize manifest={} fetched={} bytes={} fetch_ms={}",
                    manifest.len(),
                    digests.len(),
                    bytes,
                    fetch_elapsed.as_millis()
                ));
            }
            // The fetch is one batch RPC; attribute its wall time to each
            // batch-read node in proportion to that node's compressed bytes
            // for the per-node transfer analytics. Inlined nodes rode the
            // action lookup, so they carry no share of the fetch time.
            let total_compressed: i64 = missing
                .iter()
                .filter(|entry| entry.contents.is_none())
                .map(|entry| entry.blob.size_bytes)
                .sum::<i64>()
                .max(1);
            // Visit leaves before parents, deferring nodes whose references
            // have not landed yet. Manifest order is root-first traversal order,
            // not a topological order (shared descendants can occur anywhere).
            // This protects intermediate nodes that are also other actions' roots.
            let mut ordered: Vec<&ManifestEntry> = missing
                .iter()
                .rev()
                .copied()
                .filter(|entry| !is_root(entry))
                .collect();
            ordered.extend(missing.iter().copied().filter(|entry| is_root(entry)));
            let mut root_stored = false;
            // The OTHER nodes only. A root that fails on its own is not evidence
            // about its children, and reporting it as one of them would
            // misdescribe which side of the graph the remote could not produce.
            //
            // Kept as digests rather than a count because `fetch_object` needs
            // to know WHICH nodes were missing: a demand load of a withheld root
            // can only be answered once those exact nodes are present, and
            // retaining the list also lets that repair batch its remote reads.
            let mut skipped_digests: Vec<Vec<u8>> = Vec::new();

            let skip = |digest: &[u8], is_root: bool, skipped: &mut Vec<Vec<u8>>| {
                if !is_root {
                    skipped.push(digest.to_vec());
                }
            };
            // Nodes the batch read did not return, root included, with their blobs.
            // Not yet evidence of eviction: a read can also be refused.
            let mut absent_remotely: Vec<(Vec<u8>, reapi::Digest)> = Vec::new();
            while !ordered.is_empty() {
                let count = ordered.len();
                let mut deferred = Vec::new();
                for entry in ordered {
                    let entry_is_root = is_root(entry);
                    if entry_is_root && !skipped_digests.is_empty() {
                        continue;
                    }
                    let (blob, inlined) = match &entry.contents {
                        Some(bytes) => (bytes, true),
                        None => match contents.get(&entry.blob.hash) {
                            Some(bytes) => (bytes, false),
                            // Incomplete graph on the server (the writer may still
                            // be uploading): skip the node, keeping its fetch
                            // instructions registered so the demand load that
                            // needs it retries — and surfaces the failure —
                            // per object.
                            None => {
                                absent_remotely.push((entry.llcas_digest.clone(), entry.blob.clone()));
                                skip(&entry.llcas_digest, entry_is_root, &mut skipped_digests);
                                continue;
                            }
                        },
                    };
                    let phase = Instant::now();
                    let Some(frame) = reapi::decompress_frame(blob) else {
                        skip(&entry.llcas_digest, entry_is_root, &mut skipped_digests);
                        continue;
                    };
                    let Some(node) = reapi::decode_frame(&frame) else {
                        skip(&entry.llcas_digest, entry_is_root, &mut skipped_digests);
                        continue;
                    };
                    let codec_elapsed = phase.elapsed();
                    if node.refs.iter().any(|child| !state.graph_present(child)) {
                        deferred.push(entry);
                        continue;
                    }
                    state
                        .ms_decode
                        .fetch_add(codec_elapsed.as_millis() as u64, Ordering::Relaxed);
                    if let Some(analytics) = &self.analytics {
                        let compressed = entry.blob.size_bytes;
                        let transfer = if inlined {
                            0.0
                        } else {
                            crate::analytics::millis(fetch_elapsed)
                                * (compressed as f64 / total_compressed as f64)
                        };
                        let codec = crate::analytics::millis(codec_elapsed);
                        if let Some(node_id) = state.printed_node_id(&entry.llcas_digest) {
                            analytics.record_cas_output(
                                node_id,
                                &entry.blob.hash,
                                frame.len() as i64,
                                compressed,
                                transfer,
                                codec,
                            );
                        }
                    }
                    let phase = Instant::now();
                    unsafe { store_node(state, &node)? };
                    root_stored |= entry_is_root;
                    state
                        .ms_store
                        .fetch_add(phase.elapsed().as_millis() as u64, Ordering::Relaxed);
                    // Mark local only while still on this generation, checked under
                    // the shard lock: a wipe/prune that clears the shards after this
                    // must not leave the freshly-fetched digest behind as a mark for
                    // a store it did not write. (invalidate bumps the counter before
                    // clearing, so a stale insert either loses the race or is cleared.)
                    {
                        let mut shard = state.shard(&entry.llcas_digest).lock().unwrap();
                        if committable(observed, state.gen_counter.load(Ordering::SeqCst)) {
                            shard.insert(entry.llcas_digest.clone());
                        }
                    }
                    if inlined {
                        state.stats_blobs_inlined.fetch_add(1, Ordering::Relaxed);
                    } else {
                        state.stats_blobs_fetched.fetch_add(1, Ordering::Relaxed);
                    }
                    if let Some(instruction) = state
                        .pending_objects
                        .lock()
                        .unwrap()
                        .get_mut(&entry.llcas_digest)
                    {
                        instruction.contents = None;
                    }
                }
                if deferred.len() == count {
                    for entry in deferred {
                        skip(&entry.llcas_digest, is_root(entry), &mut skipped_digests);
                    }
                    break;
                }
                ordered = deferred;
            }
            // Reported once, AFTER the pass, in three distinct shapes. Deciding
            // it at the root's turn in the loop saw only the first: nothing runs
            // after the root, and a root already on disk never enters the loop at
            // all. The counts are against `missing`, not `manifest`, because that
            // is the set this pass was actually responsible for fetching:
            // measuring against the whole graph reads as `skipped=1 of 40` when
            // only two nodes were in play, which under-reports the failure rate
            // this counter exists to trend.
            if !remote.declining_reads() {
                self.distrust_snapshots_advertising(&confirmed_evicted(&absent_remotely, |blobs| {
                    remote.find_missing(blobs)
                }));
            }
            let root_already_local = !root_pending;
            let skipped = skipped_digests.len();
            // Now narrow the pessimistic record to what the pass actually
            // found, or drop it. Only reached when nothing above returned early,
            // which is the point: an error path leaves the strong claim standing.
            if let Some(root) = &root_digest {
                let mut withheld = state.withheld_roots.lock().unwrap();
                if root_stored {
                    // This pass published the root over a complete closure, so
                    // there is nothing left to withhold.
                    withheld.remove(root);
                } else if skipped > 0 {
                    withheld.insert(root.clone(), std::mem::take(&mut skipped_digests));
                } else if root_pending {
                    // Children all landed and the root's own blob did not. The
                    // absence of a usable instruction is what refuses it, and an
                    // empty owed set would make the guard wave it through.
                    withheld.remove(root);
                }
            }
            if skipped > 0 || (root_pending && !root_stored) {
                state
                    .stats_incomplete_closures
                    .fetch_add(1, Ordering::Relaxed);
                let root_hex = root_digest
                    .as_deref()
                    .map(crate::analytics::hex_upper)
                    .unwrap_or_default();
                if root_already_local {
                    // The one this crate cannot withhold its way out of: the root
                    // was stored by an earlier pass or a demand load, so it is
                    // present over a closure this pass just failed to complete.
                    // The local-hit closure check rejects this old state, but
                    // count it so existing damaged stores remain observable.
                    crate::log_line(&format!(
                        "incomplete closure, root already local: root={} skipped={} of {}",
                        root_hex,
                        skipped,
                        missing.len()
                    ));
                } else if skipped > 0 {
                    crate::log_line(&format!(
                        "incomplete closure, root withheld: root={} skipped={} of {}",
                        root_hex,
                        skipped,
                        missing.len()
                    ));
                } else {
                    // The remote produced the children but not the root itself,
                    // so the graph is unusable for a different reason than the
                    // withhold: retrying it is pointless until the root's blob is
                    // actually serveable.
                    crate::log_line(&format!(
                        "incomplete closure, root unavailable: root={} of {}",
                        root_hex,
                        missing.len()
                    ));
                }
            }
        }
        if let Some(root) = manifest.first() {
            if state.graph_present(&root.llcas_digest) {
                state
                    .withheld_roots
                    .lock()
                    .unwrap()
                    .remove(&root.llcas_digest);
            }
        }
        Ok(())
    }

    /// Queues a demand-path value graph for the materializer pool.
    fn enqueue_materialize(
        &self,
        state: &PathState,
        remote: &Arc<Remote>,
        manifest: Vec<ManifestEntry>,
        observed: u64,
    ) {
        let id = self.job_counter.fetch_add(1, Ordering::Relaxed);
        self.materialize_jobs.lock().unwrap().insert(
            id,
            MaterializeJob {
                cas_path: state.cas_path.clone(),
                remote: remote.clone(),
                manifest,
                observed,
            },
        );
        self.materializer.enqueue(id.to_be_bytes().to_vec());
    }

    fn materialize_job(&self, item: &[u8]) {
        let Ok(id_bytes) = <[u8; 8]>::try_from(item) else {
            return;
        };
        let id = u64::from_be_bytes(id_bytes);
        // The entry stays until the job ends, which is what keeps
        // `reclaim_idle` from releasing the store while the job writes to it.
        let taken = self.materialize_jobs.lock().unwrap().get_mut(&id).map(|job| {
            let manifest = std::mem::take(&mut job.manifest);
            (job.cas_path.clone(), job.remote.clone(), manifest, job.observed)
        });
        let Some((cas_path, remote, manifest, observed)) = taken else {
            return;
        };
        let _running = RunningJob {
            jobs: &self.materialize_jobs,
            id,
        };
        let Ok(state) = self.path_state(&cas_path) else {
            return;
        };
        // A store released while idle reopens for its queued work. One whose
        // directory is gone, or that the registry forgot, drops it: its fetches
        // would be stored nowhere.
        if !self.check_generation(state) {
            let registered = self.path_instance.lock().unwrap().contains_key(&cas_path);
            if !registered || !self.await_service(state) {
                return;
            }
        }
        if let Err(message) = self.materialize_manifest(&remote, state, &manifest, observed) {
            crate::log_line(&format!("background materialize failed: {message}"));
        }
    }

    fn read_materialization_blobs(
        &self,
        remote: &Remote,
        digests: &[reapi::Digest],
    ) -> Result<HashMap<String, Vec<u8>>, String> {
        // The Remote stays alive for every caller and identifies both endpoint
        // and instance. Requests to different remotes must never share results.
        self.blob_reads
            .read(remote as *const Remote as usize, digests, |owned| {
                remote.batch_read_after_action_result(owned)
            })
    }

    /// The demand-fetch coalescer for an instance, created on first use.
    fn coalescer_for(&self, instance: &str) -> Arc<DemandCoalescer> {
        let mut coalescers = self.demand_coalescers.lock().unwrap();
        coalescers
            .entry(instance.to_string())
            .or_insert_with(|| Arc::new(DemandCoalescer::new()))
            .clone()
    }

    /// Batch-reads every owed node whose instruction this proxy already holds and
    /// whose bytes it does not, seeding those bytes back into `pending_objects`
    /// so the repair loop stores them without a round trip each.
    ///
    /// Deliberately best-effort and side-effect-only. Nodes already local, nodes
    /// whose instruction is inlined, and nodes only the snapshot can name are all
    /// left for the loop to handle per child; an unroutable instance or a failed
    /// batch simply seeds nothing and the loop behaves as it did before. So this
    /// can make the repair cheaper and can never make it wrong.
    fn prefetch_owed(
        &self,
        state: &'static PathState,
        cas_path: &str,
        declared_instance: &str,
        owed: &[Vec<u8>],
    ) {
        let wanted = {
            let pending = state.pending_objects.lock().unwrap();
            let publish = state.publish_cache.lock().unwrap();
            owed_needing_fetch(
                owed,
                |child| state.load_present(child),
                |child| match pending.get(child) {
                    Some(PendingFetch { blob, contents }) => {
                        Some((blob.clone(), contents.is_some()))
                    }
                    None => publish
                        .get(child)
                        .map(|(blob, _refs, _chunked)| (blob.clone(), false)),
                },
            )
        };
        if wanted.is_empty() {
            return;
        }
        let Some(instance) = self.resolve_instance(cas_path, declared_instance) else {
            return;
        };
        let remote = self.remote_for(&instance);
        let digests: Vec<reapi::Digest> = wanted.iter().map(|(_, blob)| blob.clone()).collect();
        let Ok(contents) = self.read_materialization_blobs(&remote, &digests) else {
            return;
        };
        let mut pending = state.pending_objects.lock().unwrap();
        for (child, blob) in wanted {
            let Some(bytes) = contents.get(&blob.hash) else {
                continue;
            };
            state
                .stats_demand_fetched_bytes
                .fetch_add(bytes.len() as u64, Ordering::Relaxed);
            pending
                .entry(child)
                .and_modify(|instruction| instruction.contents = Some(bytes.clone()))
                .or_insert_with(|| PendingFetch {
                    blob: blob.clone(),
                    contents: Some(bytes.clone()),
                });
        }
    }

    /// Fetches one blob for a demand load, coalescing with other demand fetches
    /// in flight for the same instance into a shared `BatchReadBlobs`.
    fn demand_fetch(
        &self,
        instance: &str,
        remote: &Arc<Remote>,
        digest: &reapi::Digest,
    ) -> Result<Option<Vec<u8>>, String> {
        self.coalescer_for(instance)
            .fetch(digest, |digests| remote.batch_read(digests))
    }

    /// Serves one FETCH_OBJECT: a demand load found `digest` missing from the
    /// local CAS. Present now (the materializer won the race) answers
    /// immediately; a registered pending fetch is executed inline (this runs
    /// on a compiler worker thread, never the build engine's serial path);
    /// anything else is a genuine not-found.
    fn fetch_object(
        &self,
        state: &'static PathState,
        cas_path: &str,
        declared_instance: &str,
        digest: &[u8],
    ) -> Result<bool, String> {
        // Restat before answering. A demand fetch can be the FIRST thing to
        // arrive after a wipe: the compiler asks for an object it could not
        // load, and nothing makes a resolve come first. Every answer below is
        // about whatever store this handle is bound to, so bound to a deleted
        // one, `load_present` reports an object the compiler cannot see and a
        // fetch stores into a directory nothing reads. Both end as the
        // `missing object` the rebind exists to prevent, and clang does not
        // survive that one. The resolve path restats for the same reason; this
        // is the door it does not cover. A store that is being reopened answers
        // not-found rather than waiting for it.
        let serving = self.check_generation(state);
        // And a demand fetch IS the build working. The resolves all land during
        // planning, so a long compile phase afterwards is nothing but these: with
        // only resolves and publishes stamping this, the machine reads as idle
        // ~90s into the phase that is most bandwidth-bound, and the idle gate
        // starts the refresh whose whole purpose was to stay out of the build's
        // way, competing for the link the fetch below is waiting on.
        state
            .last_used
            .store(self.epoch.elapsed().as_millis() as u64, Ordering::Relaxed);
        if !serving {
            return Ok(false);
        }
        let mut repairing = Vec::new();
        self.fetch_object_inner(state, cas_path, declared_instance, digest, &mut repairing)
    }

    fn prepare_action(
        &self,
        state: &'static PathState,
        cas_path: &str,
        instance: &str,
        root: &[u8],
    ) -> Result<bool, String> {
        state.stats_prepares.fetch_add(1, Ordering::Relaxed);
        let present = state.load_present(root);
        let guarded = state.withheld_roots.lock().unwrap().contains_key(root);
        let retained = state.fetchable(root);
        if !present && !guarded && retained {
            state.stats_prepare_retained.fetch_add(1, Ordering::Relaxed);
        }
        // Completed guards are temporary. The retained instruction can still
        // rebuild the graph, with decoded-reference and store-time closure checks.
        let outcome = if present || guarded || retained {
            self.fetch_object(state, cas_path, instance, root)
        } else {
            Ok(false)
        };
        if matches!(outcome, Ok(true)) {
            state.failed_prepares.lock().unwrap().remove(root);
        } else {
            state.failed_prepares.lock().unwrap().insert(root.to_vec());
            let misses = state.stats_prepare_misses.fetch_add(1, Ordering::Relaxed) + 1;
            if misses.is_power_of_two() {
                crate::log_line(&format!(
                    "action preparation failed: {misses} failures for {cas_path}; next resolve refreshes remote metadata"
                ));
            }
        }
        outcome
    }

    /// `repairing` tracks both manifest repairs and decoded-reference traversal,
    /// breaking cycles and bounding recursion even without a manifest guard.
    fn fetch_object_inner(
        &self,
        state: &'static PathState,
        cas_path: &str,
        declared_instance: &str,
        digest: &[u8],
        repairing: &mut Vec<Vec<u8>>,
    ) -> Result<bool, String> {
        if state.graph_present(digest) {
            return Ok(true);
        }
        // Repair the manifest's owed nodes as a batch before decoding the root.
        // A root may also be another graph's intermediate node, so apply this
        // at every recursion level. The decoded-reference check below remains
        // necessary when a completed/evicted guard or a proxy restart leaves
        // only the per-object instruction.
        let owed = state.withheld_roots.lock().unwrap().get(digest).cloned();
        if let Some(owed) = owed {
            // Content addressing makes the object graph acyclic, but this stack
            // walks the withheld map, which is ordinary state and carries no such
            // promise. A repeat visit means the closure cannot be proven whole
            // from here, and unproven withholds.
            if repairing.iter().any(|root| root == digest) || repairing.len() >= MAX_REPAIR_DEPTH {
                state
                    .stats_withheld_roots_refused
                    .fetch_add(1, Ordering::Relaxed);
                crate::log_line(&format!(
                    "withheld root not produced, repair chain cycled or ran too deep: root={} depth={}",
                    crate::analytics::hex_upper(digest),
                    repairing.len()
                ));
                return Ok(false);
            }
            repairing.push(digest.to_vec());
            // ONE batch read for everything the repair is about to need.
            //
            // Without this the loop below calls `demand_fetch` per child, and
            // `demand_fetch` only coalesces with requests already in flight from
            // OTHER threads, so a serial loop never coalesces with itself: N
            // children became N `BatchReadBlobs` round trips. `materialize_manifest`
            // makes the argument against exactly that a few hundred lines up,
            // with a measurement behind it (6-way splitting of ~23-blob sets
            // pinned per-resolve latency at per-RPC cost times groups), and the
            // repair has the whole owed list up front, so it has no excuse.
            //
            // Seeding the instructions rather than storing here keeps every other
            // rule in one place: the loop below still handles nested withheld
            // roots, snapshot-sourced instructions and the cycle guard, and it
            // drops each `contents` as soon as the node is stored, so the bytes
            // are held only across this repair.
            self.prefetch_owed(state, cas_path, declared_instance, &owed);
            let mut repaired = true;
            for child in &owed {
                match self.fetch_object_inner(state, cas_path, declared_instance, child, repairing) {
                    Ok(true) => {}
                    // A transport failure is not evidence the closure is
                    // whole, so it withholds like an absence.
                    Ok(false) | Err(_) => {
                        repaired = false;
                        break;
                    }
                }
            }
            repairing.pop();
            if !repaired {
                state
                    .stats_withheld_roots_refused
                    .fetch_add(1, Ordering::Relaxed);
                crate::log_line(&format!(
                    "withheld root not produced, closure still incomplete: root={} owed={}",
                    crate::analytics::hex_upper(digest),
                    owed.len()
                ));
                return Ok(false);
            }
            state.withheld_roots.lock().unwrap().remove(digest);
            state
                .stats_withheld_roots_repaired
                .fetch_add(1, Ordering::Relaxed);
            crate::log_line(&format!(
                "withheld root repaired, closure completed on demand: root={} owed={}",
                crate::analytics::hex_upper(digest),
                owed.len()
            ));
        }
        let pending = state.pending_objects.lock().unwrap().get(digest).cloned();
        // Second source of fetch instructions: nodes this machine PUBLISHED.
        // A Hit served for a locally-published entry never fetched a manifest
        // (its objects were local), so a prune that removes them leaves no
        // pending entry — but the publisher's node cache knows the uploaded
        // blob digest, and the blob is on the remote by publish order.
        let pending = pending.or_else(|| {
            state
                .publish_cache
                .lock()
                .unwrap()
                .get(digest)
                .map(|(blob, _refs, _chunked)| PendingFetch {
                    blob: blob.clone(),
                    contents: None,
                })
        });
        // Third source: the instance's snapshot node table. A restarted proxy
        // has empty maps while Apple's persistent local action cache keeps
        // serving associations that never pass through RESOLVE, so a prune of
        // their objects lands here with no instruction anywhere — but the
        // snapshot knows every advertised node's blob.
        let pending = match pending {
            Some(pending) => Some(pending),
            None => self.snapshot_fetch_instruction(cas_path, declared_instance, digest),
        };
        let Some(pending) = pending else {
            return Ok(false);
        };
        let blob = pending.blob.clone();
        let inlined = pending.contents.is_some();
        let fetch_started = Instant::now();
        let blob_bytes = match pending.contents {
            Some(bytes) => bytes,
            None => {
                let Some(instance) = self.resolve_instance(cas_path, declared_instance) else {
                    return Ok(false);
                };
                let remote = self.remote_for(&instance);
                match self.demand_fetch(&instance, &remote, &blob)? {
                    Some(bytes) => {
                        state
                            .stats_demand_fetched_bytes
                            .fetch_add(bytes.len() as u64, Ordering::Relaxed);
                        bytes
                    }
                    None => {
                        if !remote.declining_reads() {
                            self.distrust_snapshots_advertising(&confirmed_evicted(
                                &[(digest.to_vec(), blob.clone())],
                                |blobs| remote.find_missing(blobs),
                            ));
                        }
                        return Ok(false);
                    }
                }
            }
        };
        let transfer = if inlined {
            0.0
        } else {
            crate::analytics::millis(fetch_started.elapsed())
        };
        let codec_started = Instant::now();
        let Some(frame) = reapi::decompress_frame(&blob_bytes) else {
            return Ok(false);
        };
        let Some(node) = reapi::decode_frame(&frame) else {
            return Ok(false);
        };
        let codec = crate::analytics::millis(codec_started.elapsed());
        // Instructions outlive the manifest's withhold (and proxy restarts can
        // reconstruct just one instruction from the snapshot). References in
        // the node itself are therefore the durable write-side safety check.
        if repairing.iter().any(|root| root == digest) || repairing.len() >= MAX_REPAIR_DEPTH {
            return Ok(false);
        }
        repairing.push(digest.to_vec());
        self.prefetch_owed(state, cas_path, declared_instance, &node.refs);
        let mut complete = true;
        for child in &node.refs {
            if !matches!(
                self.fetch_object_inner(state, cas_path, declared_instance, child, repairing),
                Ok(true)
            ) {
                complete = false;
                break;
            }
        }
        repairing.pop();
        if !complete {
            return Ok(false);
        }
        unsafe { store_node(state, &node)? };
        if let Some(analytics) = &self.analytics {
            if let Some(node_id) = state.printed_node_id(digest) {
                analytics.record_cas_output(
                    node_id,
                    &blob.hash,
                    frame.len() as i64,
                    blob.size_bytes,
                    transfer,
                    codec,
                );
            }
        }
        // Retain the digest-only instruction — including one the snapshot
        // fallback just reconstructed — so the next prune of this object is
        // produced without another snapshot wait.
        state
            .pending_objects
            .lock()
            .unwrap()
            .entry(digest.to_vec())
            .and_modify(|instruction| instruction.contents = None)
            .or_insert(PendingFetch {
                blob,
                contents: None,
            });
        state.stats_demand_fetched.fetch_add(1, Ordering::Relaxed);
        Ok(true)
    }

    /// Fetch instructions reconstructed from the instance's snapshot, for a
    /// digest neither `pending_objects` nor `publish_cache` knows. Kicks off
    /// the snapshot fetch when the instance has none yet (after a restart,
    /// FETCH_OBJECT can arrive before any RESOLVE) and waits briefly for it —
    /// this path already blocks a compiler worker thread on network I/O.
    fn snapshot_fetch_instruction(
        &self,
        cas_path: &str,
        declared_instance: &str,
        digest: &[u8],
    ) -> Option<PendingFetch> {
        let instance = self.resolve_instance(cas_path, declared_instance)?;
        let remote = self.remote_for(&instance);
        self.ensure_snapshot(&instance, &remote);
        let deadline = Instant::now() + SNAPSHOT_FETCH_WAIT;
        let snapshot = loop {
            if let Some(snapshot) = self.snapshot_ready(&instance) {
                break snapshot;
            }
            let fetching = matches!(
                self.snapshots.lock().unwrap().get(&instance),
                Some(SnapshotState::Fetching)
            );
            if !fetching || Instant::now() >= deadline {
                return None;
            }
            std::thread::sleep(Duration::from_millis(50));
        };
        let index = *snapshot.node_index.get(digest)?;
        let (_, blob) = &snapshot.nodes[index as usize];
        Some(PendingFetch {
            blob: blob.clone(),
            contents: None,
        })
    }

    /// Whether the path's store can answer now. Detects a wiped-and-recreated
    /// on-disk CAS (a deleted DerivedData, or a per-job directory, under this
    /// long-lived proxy) from a change in the CAS directory's identity, and
    /// rebinds the handle to the new store through `reopen_cas`, which also drops
    /// the now-stale marks (`known_local`, `publish_cache`). Called at the head
    /// of every resolve and demand fetch and before a snapshot warms the path,
    /// so it covers uncached/changed keys and parallel builds, not only
    /// re-requested cached Hits.
    ///
    /// It never waits for the rebind, nor for a path's first open, which takes
    /// the same route. The caller that sees the change hands `reopen_cas` to a
    /// `cas-reopen` thread, and every caller gets `false` until that thread
    /// finishes, and for `REOPEN_RETRY_INTERVAL` after it fails. A resolve
    /// answers `false` with a miss, so the compiler compiles, and no resolve
    /// filters against `known_local` while it is being cleared. The open is an
    /// FFI call that can block indefinitely and cannot be cancelled: when it
    /// ran while holding `binding`, every lookup on the path parked behind it
    /// until the plugin's 120s socket timeout. So `binding` is held only to read
    /// and claim, at most one open runs per path, and one still running after
    /// `STORE_STALL_REPORT` is reported through `StoreStalls`.
    fn check_generation(&self, state: &'static PathState) -> bool {
        let current = cas_generation(&state.cas_path);
        let verdict = {
            let mut binding = state.binding.lock().unwrap();
            let verdict = store_verdict(&binding, current, Instant::now());
            match verdict {
                StoreVerdict::Serve => {
                    if current.is_some() {
                        binding.generation = current;
                    }
                }
                StoreVerdict::Reopen(_) => {
                    binding.reopen = Reopen::InFlight;
                    binding.open_started = Some(Instant::now());
                }
                StoreVerdict::Unavailable => {}
            }
            verdict
        };
        let StoreVerdict::Reopen(target) = verdict else {
            return verdict == StoreVerdict::Serve;
        };
        let spawned = std::thread::Builder::new()
            .name("cas-reopen".into())
            .spawn(move || state.finish_reopen(target));
        if let Err(error) = spawned {
            let mut binding = state.binding.lock().unwrap();
            binding.open_started = None;
            binding.reopen = Reopen::Failed { at: Instant::now() };
            drop(binding);
            crate::log_line(&format!(
                "cas reopen could not start for {}: {error}",
                state.cas_path
            ));
        }
        false
    }

    /// `check_generation`, waiting for an open that started less than
    /// `OPEN_WAIT` ago. An open that is still running after that answers
    /// `false` at once, as before, so a blocked one holds a request up for at
    /// most `OPEN_WAIT` after it started.
    fn check_generation_awaiting_open(&self, state: &'static PathState) -> bool {
        loop {
            if self.check_generation(state) {
                return true;
            }
            let open_started = state.binding.lock().unwrap().open_started;
            match open_started {
                Some(started) if started.elapsed() < OPEN_WAIT => {
                    std::thread::sleep(Duration::from_millis(2));
                }
                _ => return false,
            }
        }
    }

    fn is_local(&self, state: &PathState, observed: u64, digest: &[u8]) -> bool {
        if state.shard(digest).lock().unwrap().contains(digest) {
            return true;
        }
        if state.load_present(digest) {
            // Memoize the authoritative load only while still on this generation:
            // a wipe/prune that cleared the shards must not have this present-now
            // fact re-inserted for what may already be a replaced store.
            let mut shard = state.shard(digest).lock().unwrap();
            if committable(observed, state.gen_counter.load(Ordering::SeqCst)) {
                shard.insert(digest.to_vec());
            }
            true
        } else {
            false
        }
    }

    /// The tags to publish a record under, preferring the pair bound the first
    /// time we accepted it over `accepted`, the pair this acceptance resolved.
    ///
    /// Binding at accept only holds for as long as we hold the queue, and the
    /// record outlives that. It sits in the spool until its upload drains, so a
    /// proxy restart mid-drain, or an unprimed Xcode build that spools before any
    /// project has primed the path, leaves it for a later `sweep` or for the
    /// plugin's own sweeper to re-send. Resolving there reads whatever is checked
    /// out by then, which is exactly how a trunk build's orphaned outputs come
    /// back tagged with the feature branch someone checked out afterwards.
    ///
    /// So the first accept, the closest we ever stand to the producing build,
    /// decides the pair (`SpoolLedger` keeps it until this binds it), the first
    /// publication attempt writes it beside the record, and every later one
    /// reads it back. Best-effort by design: a record we never accepted while
    /// primed has no sidecar, and resolving live is the only guess left.
    ///
    /// Runs on the publisher, never on a request thread: the sidecar lives in
    /// the store's directory, where a file operation can block indefinitely.
    /// One thread at a time binds a record, so a copy queued with other tags
    /// reads what the first wrote.
    fn bind_tags(&self, cas_path: &str, record_path: &str, accepted: (String, String)) -> (String, String) {
        let identity = record_identity(record_path);
        let _turn = self.spool_ledger.turn_to_bind(identity.clone());
        let sidecar = tags_path(record_path);
        let bound = self.stalls.watch(cas_path, "writing a publication's tags", || {
            if let Ok(contents) = std::fs::read(&sidecar) {
                if let Some(bound) = decode_tags(&contents) {
                    return bound;
                }
            }
            // A torn write would be read back as "no sidecar" and re-resolved,
            // so failing here costs a re-resolve, never a wrong tag.
            let _ = std::fs::write(&sidecar, encode_tags(&accepted.0, &accepted.1));
            accepted
        });
        self.spool_ledger.settle(&identity, false);
        bound
    }

    /// Deletes a spool record and its tags, tracked as work in the store's
    /// directory.
    fn remove_spooled(&self, record_path: &str) {
        self.stalls.watch(&spool_owner(record_path), "removing a spooled publication", || {
            remove_record(record_path)
        });
    }

    /// The spool cleaner's work: removes a rejected record, after which a later
    /// acceptance of it is judged by the policy then.
    fn clean_spooled(&self, record_path: &str) {
        self.remove_spooled(record_path);
        self.spool_ledger.settle(&record_identity(record_path), true);
    }

    /// Queues a record for the publisher pool.
    fn enqueue_publish(&self, cas_path: &str, instance: &str, record_path: &str) {
        if let Some(item) = self.publish_item_bytes(cas_path, instance, record_path) {
            self.publisher.enqueue(item);
        }
    }

    /// The publisher item for a record: instance + cas_path + the (branch, trunk)
    /// resolved here + record path. `None` when the project does not upload, in
    /// which case the record is queued for removal. Touches no file in the
    /// store's directory, so a request can call it.
    ///
    /// The tags are resolved NOW, when the build hands us the record, and not
    /// where they are used (the upload, which runs after the queue wait, the
    /// existence probe and the closure's blob transfers, tens of seconds over
    /// a WAN link, and mostly AFTER the build that produced them has exited).
    ///
    /// Resolving there would read whatever the registry says by then, and the
    /// registry moves: a shared CI runner rewrites it on every job's setup. So
    /// job A's still-draining outputs would be tagged with job B's branch, and a
    /// trunk build's outputs would land tagged `feature` and drop out of the
    /// trunk view they belong in.
    ///
    /// Binding at accept costs a `stat`: the context is memoized, so this reads
    /// the registry only when setup has replaced it or the TTL has run out.
    ///
    /// A record accepted before is held to that acceptance (`SpoolLedger`) until
    /// it is on disk: a rejected record stays rejected until the cleaner has
    /// tried to remove it, and an accepted one keeps its tags until the
    /// publisher has written them beside it.
    fn publish_item_bytes(&self, cas_path: &str, instance: &str, record_path: &str) -> Option<Vec<u8>> {
        // The project's answer, enforced where both lanes meet. The plugin
        // declines to publish when its own option says so, but that option only
        // reaches Swift: the build system's Clang caching creates its CAS with a
        // plugin path and no options, so it asks to publish regardless. Its
        // records arrive here, and so do the sweeper's, so refusing here is what
        // makes `upload: false` mean it.
        let decided = if self.upload_enabled(instance) {
            SpoolDecision::Tags(
                self.resolve_branch(instance).unwrap_or_default(),
                self.resolve_trunk(instance).unwrap_or_default(),
            )
        } else {
            SpoolDecision::Rejected
        };
        let (branch, trunk) = match self.spool_ledger.accept(record_identity(record_path), decided) {
            SpoolDecision::Tags(branch, trunk) => (branch, trunk),
            SpoolDecision::Rejected => {
                // The record is already durable. The Clang lane wrote it before
                // asking, because its plugin instance never saw the policy, so
                // refusing the request without dropping the record leaves it for
                // every later sweep to find: the spool grows without bound, and
                // the first time the policy reads as enabled (the project turns
                // uploads on, or a registry read fails open) it hands the sweeper
                // a backlog of everything produced while the project was
                // read-only.
                self.spool_cleaner.enqueue(record_path.as_bytes().to_vec());
                return None;
            }
        };
        let mut item = Vec::with_capacity(
            8 + instance.len() + cas_path.len() + branch.len() + trunk.len() + record_path.len(),
        );
        item.extend_from_slice(&(instance.len() as u16).to_be_bytes());
        item.extend_from_slice(instance.as_bytes());
        item.extend_from_slice(&(cas_path.len() as u16).to_be_bytes());
        item.extend_from_slice(cas_path.as_bytes());
        // Empty encodes `None`: neither resolver can yield an empty branch name
        // (both reject it), so the round trip is lossless.
        item.extend_from_slice(&(branch.len() as u16).to_be_bytes());
        item.extend_from_slice(branch.as_bytes());
        item.extend_from_slice(&(trunk.len() as u16).to_be_bytes());
        item.extend_from_slice(trunk.as_bytes());
        item.extend_from_slice(record_path.as_bytes());
        Some(item)
    }

    /// PUBLISH_WAIT: publishes a record while the build that wrote it waits,
    /// and reports whether the remote is still owed it.
    ///
    /// On CI outside a Tuist runner the store, and usually the machine, go away
    /// with the job, so a record still spooled when it ends is an upload that
    /// never happens. The put that wrote the record waits here instead, and the
    /// compile or build-system task that issued it finishes once its output is
    /// on the remote. The publication runs on a thread of its own rather than in
    /// the pool: queued there it would wait out the background work ahead of it,
    /// and this way the waits are bounded by how many compiles the build runs.
    ///
    /// Nothing waits when nothing is owed (the project does not upload, or the
    /// remote already holds this value and at most its tags would move), when
    /// the remote is shedding writes, or while `UploadWaitBreaker` holds waits
    /// off; the record then goes to the pool as a PUBLISH would. A wait that runs
    /// out of budget leaves its publication running.
    ///
    /// The calling thread reads and writes no file in the store's directory,
    /// where an operation can block indefinitely: the `cas-upload-wait` thread
    /// reads the record and checks it is gone, so this answers at the end of the
    /// budget whatever that thread is stuck on.
    fn publish_and_wait(
        &'static self,
        cas_path: &str,
        declared: &str,
        record_path: &str,
        budget: Duration,
    ) -> bool {
        let deadline = Instant::now() + budget;
        let Some(instance) = self.resolve_instance(cas_path, declared) else {
            // Left spooled for a sweep once a build primes the path, as PUBLISH
            // does.
            self.note_unprimed(cas_path);
            return false;
        };
        let Some(item) = self.publish_item_bytes(cas_path, &instance, record_path) else {
            return true;
        };
        let Ok(state) = self.path_state(cas_path) else {
            self.publisher.enqueue(item);
            return false;
        };
        // Nothing to wait for: the publication needs the store, and one that is
        // released or being opened does not serve until its open ends.
        if !self.check_generation(state) {
            state.stats_upload_unwaited.fetch_add(1, Ordering::Relaxed);
            self.publisher.enqueue(item);
            return false;
        }
        let admission = if self.remote_for(&instance).shedding_writes() {
            None
        } else {
            self.upload_wait.admit(reapi::now_ms())
        };
        let Some(admission) = admission else {
            state.stats_upload_unwaited.fetch_add(1, Ordering::Relaxed);
            self.publisher.enqueue(item);
            return false;
        };

        let started = Instant::now();
        let (sender, receiver) = std::sync::mpsc::channel();
        let running = item.clone();
        let waited_record = record_path.to_string();
        let outcome = match std::thread::Builder::new()
            .name("cas-upload-wait".into())
            .spawn(move || {
                let report = self.run_waited_publication(state, &waited_record, running);
                let _ = sender.send(report);
            }) {
            Ok(_) => await_publication(&receiver, deadline, || {
                self.upload_wait.releases(admission)
            }),
            Err(error) => {
                crate::log_line(&format!("upload wait could not start: {error}"));
                self.publisher.enqueue(item);
                UploadWaitOutcome::Failed
            }
        };
        if outcome == UploadWaitOutcome::AlreadyPublished {
            self.upload_wait.forgo(admission);
            return true;
        }
        self.upload_wait.record(admission, outcome, reapi::now_ms());
        state
            .ms_upload_wait
            .fetch_add(started.elapsed().as_millis() as u64, Ordering::Relaxed);
        if outcome == UploadWaitOutcome::Published {
            state.stats_upload_waited.fetch_add(1, Ordering::Relaxed);
            true
        } else {
            // A failed publication keeps its record for the next sweep, and a
            // stalled one is still running.
            state.stats_upload_unwaited.fetch_add(1, Ordering::Relaxed);
            false
        }
    }

    /// The `cas-upload-wait` thread's half of `publish_and_wait`: publishes
    /// `item` now unless the remote already holds its value, and reports how it
    /// ended.
    fn run_waited_publication(
        &self,
        state: &'static PathState,
        record_path: &str,
        item: Vec<u8>,
    ) -> WaitedPublication {
        let cas_path = &state.cas_path;
        let already = self.stalls.watch(cas_path, "reading a spooled publication", || {
            value_already_published(state, record_path)
        });
        if already {
            self.publisher.enqueue(item);
            return WaitedPublication::AlreadyPublished;
        }
        let ran = self.publisher.run_now(item);
        // A record is deleted only by a publication that succeeded or found
        // nothing to upload, so the file still being there is a failure.
        let gone = ran
            && self.stalls.watch(cas_path, "reading a spooled publication", || {
                !Path::new(record_path).exists()
            });
        if gone {
            WaitedPublication::Published
        } else {
            WaitedPublication::Failed
        }
    }

    fn publish_item(&self, item: &[u8]) {
        let Some((instance, rest)) = take_u16_field(item) else {
            return;
        };
        let Some((cas_path, rest)) = take_u16_field(rest) else {
            return;
        };
        let Some((branch, rest)) = take_u16_field(rest) else {
            return;
        };
        let Some((trunk, record_path)) = take_u16_field(rest) else {
            return;
        };
        let instance = String::from_utf8_lossy(instance).into_owned();
        let cas_path = String::from_utf8_lossy(cas_path).into_owned();
        let record_path = String::from_utf8_lossy(record_path).into_owned();
        // Read first: a record another publication already removed must not
        // get a sidecar written for it.
        let read = self.stalls.watch(&cas_path, "reading a spooled publication", || {
            std::fs::read(&record_path)
        });
        let Ok(bytes) = read else {
            self.spool_ledger.settle(&record_identity(&record_path), false);
            return;
        };
        let accepted = (
            String::from_utf8_lossy(branch).into_owned(),
            String::from_utf8_lossy(trunk).into_owned(),
        );
        let (branch, trunk) = self.bind_tags(&cas_path, &record_path, accepted);
        let branch = non_empty(&branch);
        let trunk = non_empty(&trunk);
        let remote = self.remote_for(&instance);
        let Ok(state) = self.path_state(&cas_path) else {
            return;
        };
        state
            .last_used
            .store(self.epoch.elapsed().as_millis() as u64, Ordering::Relaxed);
        // A publication reads its graph from the store. One that is released or
        // being reopened keeps the record for the next sweep, and this check is
        // what starts the reopen of a released one.
        if !self.check_generation(state) {
            return;
        }
        let Some(record) =
            PublishRecord::decode_body(&bytes, Some(std::path::PathBuf::from(&record_path)))
        else {
            self.remove_spooled(&record_path);
            return;
        };
        // Only a completed publication can suppress another matching record.
        // A remote Candidate may have failed to restore, in which case this
        // record repairs the missing remote bytes after a safe recompile.
        // Revalidate candidates in `publish`; lookup metadata alone is not
        // enough to discard the only durable replacement upload.
        //
        // But `resolved` remembers the value, not the tag it carries remotely,
        // and a trunk build's re-put is the reclaim path: the entry it matches
        // may still be tagged with a feature branch, and only republishing it
        // under the trunk tag pulls it into the trunk view (`sticky_branch`
        // then lets trunk claim it). So a trunk re-put must reach `publish` even
        // when the value matches; only a feature, local, or untagged re-put,
        // which reclaims nothing into trunk, is free to drop here.
        let value_matches = {
            let resolved = state.resolved.lock().unwrap();
            matches!(resolved.get(&record.key), Some(Resolution::Hit(value)) if value == &record.value_digest)
        };
        if is_redundant_reput(branch.as_deref(), trunk.as_deref(), value_matches) {
            self.remove_spooled(&record_path);
            return;
        }
        let observed = state.gen_counter.load(Ordering::SeqCst);
        match self.publish(&remote, state, &record, branch.as_deref(), trunk.as_deref()) {
            Ok(()) => {
                self.remove_spooled(&record_path);
                state.stats_published.fetch_add(1, Ordering::Relaxed);
                let mut resolved = state.resolved.lock().unwrap();
                // The upload may finish after the store it read was replaced.
                // That new store still needs fresh metadata and materialization.
                if committable(observed, state.gen_counter.load(Ordering::SeqCst)) {
                    state
                        .failed_prepares
                        .lock()
                        .unwrap()
                        .remove(&record.value_digest);
                    resolved.insert(
                        record.key.clone(),
                        Resolution::Hit(record.value_digest.clone()),
                    );
                }
            }
            Err(reason) => {
                // A shed is already reported once per window by the breaker that
                // armed it, and every publication queued behind it fails for the
                // same reason. Saying so per record buries the line that
                // explains them in thousands of copies of itself.
                if reason != "remote shedding writes" && reason != CREDENTIAL_REFUSED {
                    crate::log_line(&format!("proxy publish failed ({reason}); record kept"));
                }
            }
        }
    }

    /// `branch`/`trunk` are the tags bound when this record was accepted (see
    /// `enqueue_publish`), not resolved here: by now the checkout may have moved.
    fn publish(
        &self,
        remote: &Remote,
        state: &'static PathState,
        record: &PublishRecord,
        branch: Option<&str>,
        trunk: Option<&str>,
    ) -> Result<(), String> {
        // Asked before anything else. A node shedding writes will refuse this
        // publication at its last RPC whatever happens in between, so the probe,
        // the closure walk and the missing-blob query would be three round trips
        // and a pile of local reads spent to reach a refusal already known. The
        // record stays on disk and the next sweep retries it, which is the same
        // contract every other publication failure has.
        if remote.shedding_writes() {
            remote.record_shed_write();
            state.stats_publish_shed.fetch_add(1, Ordering::Relaxed);
            return Err("remote shedding writes".into());
        }
        // Its requests would not be sent, so the closure walk would be wasted.
        if remote.publication_refused() {
            return Err(CREDENTIAL_REFUSED.into());
        }
        let op_start = Instant::now();
        // Existence probe: only the first entry's digest is compared, so skip
        // the wildcard inline hint the resolve path uses.
        if let Ok(Some(manifest)) = remote.probe_action(&record.key) {
            if manifest.first().map(|entry| entry.llcas_digest.as_slice())
                == Some(record.value_digest.as_slice())
            {
                // Same bytes, so there is nothing to upload. That used to end
                // it, which meant a trunk build could recompute a result a
                // feature branch had published first and never take the tag
                // back: the entry stayed `feature` and stayed out of the trunk
                // view forever, which is the reclaim half of what this scoping
                // is for. Bytes are no longer the whole of an entry's identity,
                // so re-send the manifest we just probed, carrying our tags and
                // nothing else. The server damps a true no-op; we cannot tell
                // one from here without asking what tag it holds, which is the
                // round trip this would be making anyway.
                if branch.is_some() || trunk.is_some() {
                    remote.update_action(&record.key, &manifest, branch, trunk)?;
                }
                return Ok(());
            }
        }
        let (entries, blobs) = walk_closure(state, &record.value_digest, remote)?;
        let missing =
            remote.find_missing(entries.iter().map(|entry| entry.blob.clone()).collect())?;
        let missing_set: HashSet<(String, i64)> = missing
            .into_iter()
            .map(|digest| (digest.hash, digest.size_bytes))
            .collect();
        let mut uploads: Vec<(reapi::Digest, Vec<u8>)> = Vec::new();
        // (printed node id, uncompressed size, compressed size, blob checksum) per
        // uploaded node, recorded once the batch transfer time is known.
        let mut upload_meta: Vec<(String, i64, i64, String)> = Vec::new();
        for (entry, (blob, chunked)) in entries.iter().zip(blobs) {
            if !missing_set.contains(&(entry.blob.hash.clone(), entry.blob.size_bytes)) {
                continue;
            }
            let bytes = match blob {
                Some(bytes) => bytes,
                None => {
                    encode_node_blob_accounted(state, &entry.llcas_digest, remote, Some(chunked))?.0
                }
            };
            if self.analytics.is_some() {
                if let Some(node_id) = state.printed_node_id(&entry.llcas_digest) {
                    let size = reapi::decompress_frame(&bytes)
                        .map(|frame| frame.len())
                        .unwrap_or(bytes.len());
                    upload_meta.push((
                        node_id,
                        size as i64,
                        entry.blob.size_bytes,
                        entry.blob.hash.clone(),
                    ));
                }
            }
            uploads.push((entry.blob.clone(), bytes));
        }
        if !uploads.is_empty() {
            let upload_start = Instant::now();
            remote.batch_update(uploads)?;
            if let Some(analytics) = &self.analytics {
                let elapsed = crate::analytics::millis(upload_start.elapsed());
                let total: i64 = upload_meta.iter().map(|(_, _, c, _)| c).sum::<i64>().max(1);
                for (node_id, size, compressed, checksum) in upload_meta {
                    let transfer = elapsed * (compressed as f64 / total as f64);
                    analytics.record_cas_output(
                        node_id,
                        &checksum,
                        size,
                        compressed,
                        transfer,
                        0.0,
                    );
                }
            }
        }
        let result = remote.update_action(&record.key, &entries, branch, trunk);
        if let Some(analytics) = &self.analytics {
            analytics.record_keyvalue(
                &record.key,
                "write",
                crate::analytics::millis(op_start.elapsed()),
            );
        }
        result
    }

    /// Clears any per-path cache grown past its bound. Called from the periodic
    /// maintenance loop; a no-op while every map stays under its cap.
    pub fn enforce_cache_bounds(&self) {
        let states: Vec<&'static PathState> =
            self.paths.lock().unwrap().values().copied().collect();
        for state in states {
            if state.resolved.lock().unwrap().len() > MAX_RESOLVED {
                state.resolved.lock().unwrap().clear();
            }
            if state.failed_prepares.lock().unwrap().len() > MAX_WITHHELD_ROOTS {
                state.failed_prepares.lock().unwrap().clear();
            }
            if state.publish_cache.lock().unwrap().len() > MAX_PUBLISH_CACHE {
                state.publish_cache.lock().unwrap().clear();
            }
            for shard in &state.known_local {
                if shard.lock().unwrap().len() > MAX_KNOWN_LOCAL_PER_SHARD {
                    shard.lock().unwrap().clear();
                }
            }
            if state.pending_objects.lock().unwrap().len() > MAX_PENDING_OBJECTS {
                state.pending_objects.lock().unwrap().clear();
            }
            state.enforce_withheld_bound(MAX_WITHHELD_ROOTS);
        }
    }

    /// Bounds the on-disk store at `cas_path`, if this proxy is the one holding
    /// it open. `None` says it holds no handle on that path, which is the
    /// caller's cue that it may prune the store itself (see `prune_store`).
    ///
    /// Deliberately does NOT register an unknown path: opening a handle here
    /// just to prune would make this call the thing keeping the store open, and
    /// the caller -- which has no handle of its own -- could then never rotate
    /// it.
    pub fn prune_ondisk(&self, cas_path: &str, limit_bytes: u64) -> Option<Result<u64, String>> {
        let state = self.paths.lock().unwrap().get(cas_path).copied()?;
        Some(state.prune_ondisk(limit_bytes))
    }

    /// Reclaims the in-memory caches (resolved map, known-local shards, publish
    /// cache) of paths whose on-disk CAS is gone or that have been idle past
    /// IDLE_RECLAIM. Called from the maintenance loop; complements
    /// `enforce_cache_bounds`, which only releases memory when a single build
    /// overruns a size cap and never for projects that simply stop being built.
    ///
    /// These caches are correctness-preserving, so clearing only forces
    /// re-work.
    ///
    /// The llcas handle is released too (`PathState::release`), because the
    /// upstream store keeps every standalone leaf it has loaded mapped until the
    /// handle is disposed, and each mapping pins a vnode: a handle held for the
    /// proxy's lifetime ends up pinning one per leaf of the store, and a machine
    /// with enough stores runs out of vnodes, which the kernel reports as "Too
    /// many open files in system". An idle store keeps its handle while its
    /// spool owes publications, which the sweep reads from it, or while
    /// materialization jobs are queued or running for it; a store whose
    /// directory is gone never does.
    /// The PathState shell (now-empty maps and fetch instructions) is retained,
    /// and the next use of the path reopens the store.
    pub fn reclaim_idle(&self) {
        self.reclaim_idle_at(self.epoch.elapsed());
    }

    /// `reclaim_idle` at `now`, measured from `epoch`.
    fn reclaim_idle_at(&self, now: Duration) {
        let paths: Vec<(String, &'static PathState)> = self
            .paths
            .lock()
            .unwrap()
            .iter()
            .map(|(cas_path, state)| (cas_path.clone(), *state))
            .collect();
        for (cas_path, state) in paths {
            let last = Duration::from_millis(state.last_used.load(Ordering::Relaxed));
            let idle = now.saturating_sub(last);
            let cas_dir_gone = std::fs::symlink_metadata(&cas_path).is_err();
            if !should_reclaim(idle, cas_dir_gone) {
                continue;
            }
            state.invalidate();
            state.publish_cache.lock().unwrap().clear();
            if cas_dir_gone {
                state.start_release("its store directory is gone".into(), || false);
            } else {
                state.start_release(format!("unused for {}m", idle.as_secs() / 60), || {
                    spool_records(&cas_path) > 0 || self.warming(&cas_path)
                });
            }
        }
    }

    /// Whether materialization jobs are queued or running for the store at
    /// `cas_path`.
    fn warming(&self, cas_path: &str) -> bool {
        self.materialize_jobs
            .lock()
            .unwrap()
            .values()
            .any(|job| job.cas_path == cas_path)
    }

    /// Prunes every store this proxy holds that has grown past its size limit
    /// (see `store_size_limit`). Called from the maintenance loop and skipped
    /// while the machine is busy: a store only rotates when the proxy's handle
    /// is its last, which a running build's compilers prevent.
    pub fn bound_stores(&self) {
        if self.busy_reason().is_some() {
            return;
        }
        let paths: Vec<(String, &'static PathState)> = self
            .paths
            .lock()
            .unwrap()
            .iter()
            .map(|(cas_path, state)| (cas_path.clone(), *state))
            .collect();
        for (cas_path, state) in paths {
            if let Some(limit) = self.store_size_limit(&cas_path) {
                self.bound_store(&cas_path, state, limit);
            }
        }
    }

    /// Prunes every registered store that has grown past its size limit, for a
    /// proxy that is starting and holds no handle yet. `bound_stores` waits for an
    /// idle machine, which one that starts the proxy for each job and stops it
    /// after (`tuist setup cache` ... `tuist teardown cache` on CI) never is, so
    /// its stores grew until llcas's fixed-size mappings filled and every build
    /// crashed the build system with "LLVM ERROR: Cannot allocate memory".
    pub fn bound_registered_stores(&self) {
        let paths: Vec<String> = self.path_instances.lock().unwrap().keys().cloned().collect();
        for cas_path in paths {
            let Some(limit) = self.store_size_limit(&cas_path) else { continue };
            // See `bound_store`.
            if spool_records(&cas_path) > 0 {
                continue;
            }
            let size = directory_size(&cas_path);
            if size <= limit {
                continue;
            }
            let sizes = indexed_generation_sizes(&generation_sizes(&cas_path));
            if plan_generations(&sizes, generation_limit(limit), true) == GenerationPlan::default() {
                continue;
            }
            match prune_store(&cas_path, generation_limit(limit)) {
                Ok(pruned) => crate::log_line(&format!(
                    "store {cas_path} occupied {size} bytes, past its {limit}-byte limit: pruning at startup reclaimed {} bytes{}",
                    pruned.reclaimed,
                    if pruned.held_open { " (held open elsewhere, so not rotated)" } else { "" }
                )),
                Err(message) => crate::log_line(&format!(
                    "store {cas_path} occupied {size} bytes, past its {limit}-byte limit: prune at startup failed: {message}"
                )),
            }
        }
    }

    /// The size limit of the store at `cas_path`: the smallest limit set by any
    /// project that has used it. Stores are shared (Xcode's default store by
    /// every project on the machine), so the limit of whichever project built
    /// last would make the bound depend on build order, and a project without a
    /// limit would lift another's.
    fn store_size_limit(&self, cas_path: &str) -> Option<u64> {
        let instances: Vec<String> = self
            .path_instances
            .lock()
            .unwrap()
            .get(cas_path)
            .map(|instances| instances.iter().cloned().collect())
            .unwrap_or_default();
        shared_store_limit(
            instances
                .iter()
                .map(|instance| self.source_context(instance).store_size_limit),
        )
    }

    /// Measures the store at `cas_path` at most once per STORE_BOUND_INTERVAL
    /// and prunes it at `generation_limit(limit)` on a `cas-bound` thread, which
    /// it returns, when the store occupies more than `limit` bytes AND its
    /// newest generation is large enough for the close to rotate. The prune
    /// claims the store, so resolves on it answer misses meanwhile, and the
    /// maintenance loop never waits for a dispose, open, or prune that blocks.
    fn bound_store(
        &self,
        cas_path: &str,
        state: &'static PathState,
        limit: u64,
    ) -> Option<std::thread::JoinHandle<()>> {
        // A prune deletes objects, and deleting one a spooled publication still
        // owes the remote strands the association naming it, which is why the
        // runner's teardown drains before it prunes. Not counted as a check, so
        // the store is measured once its spool empties.
        if spool_records(cas_path) > 0 {
            return None;
        }
        {
            let mut checked = self.store_bound_checked.lock().unwrap();
            if checked
                .get(cas_path)
                .is_some_and(|at| at.elapsed() < STORE_BOUND_INTERVAL)
            {
                return None;
            }
            checked.insert(cas_path.to_string(), Instant::now());
        }
        let size = directory_size(cas_path);
        if size <= limit {
            return None;
        }
        // A prune disposes the handle, drops the marks and takes the path out of
        // service, so it only runs when it would rotate or collect something.
        let sizes = indexed_generation_sizes(&generation_sizes(cas_path));
        if plan_generations(&sizes, generation_limit(limit), true) == GenerationPlan::default() {
            return None;
        }
        let spawned = std::thread::Builder::new()
            .name("cas-bound".into())
            .spawn(move || match state.prune_ondisk(generation_limit(limit)) {
                Ok(reclaimed) => crate::log_line(&format!(
                    "store {} occupied {size} bytes, past its {limit}-byte limit: pruning reclaimed {reclaimed} bytes",
                    state.cas_path
                )),
                Err(message) => crate::log_line(&format!(
                    "store {} occupied {size} bytes, past its {limit}-byte limit: prune failed: {message}",
                    state.cas_path
                )),
            });
        match spawned {
            Ok(handle) => Some(handle),
            Err(error) => {
                crate::log_line(&format!("store prune could not start for {cas_path}: {error}"));
                None
            }
        }
    }

    /// Why background snapshot work should wait, or None when the machine is
    /// free enough to do it. Two signals, both cheap enough for every tick:
    ///
    /// - a recent CAS operation, meaning a build is running (or just was). This
    ///   is the traffic a refresh would actually be stealing from, and it is the
    ///   one case where slowing the machine down also slows down the very build
    ///   the cache exists to make fast.
    /// - the load average per core, which catches whatever else is running,
    ///   since a machine busy with something other than a build never touches
    ///   the CAS and would otherwise read as idle.
    ///
    /// Note this does not sense network throughput. A build's own fetches are
    /// covered by the first signal; unrelated saturation (a big download) is
    /// not, and would need per-interface counters to see.
    fn busy_reason(&self) -> Option<String> {
        let now = self.epoch.elapsed();
        let idle = self
            .paths
            .lock()
            .unwrap()
            .values()
            .map(|state| Duration::from_millis(state.last_used.load(Ordering::Relaxed)))
            .max()
            .map(|last_op| now.saturating_sub(last_op));
        busy_verdict(idle, load_per_core())
    }

    /// Rate-limits the "holding off" line to BUSY_LOG_INTERVAL.
    fn log_busy(&self, reason: &str) {
        let mut logged_at = self.busy_logged_at.lock().unwrap();
        let now = Instant::now();
        if logged_at.is_some_and(|at| now.duration_since(at) < BUSY_LOG_INTERVAL) {
            return;
        }
        *logged_at = Some(now);
        crate::log_line(&format!("snapshot refresh held off: {reason}"));
    }

    /// Sweeps orphaned publication records for every known CAS path whose
    /// instance the proxy knows (an unprimed path has nothing to publish to).
    ///
    /// Walks the registered paths, not the stores the proxy holds open: it opens
    /// only the store each instance used last, and a record spooled under
    /// another is owed all the same. Reading a spool opens nothing; a store is
    /// opened only to publish a record, and released once it goes idle again.
    pub fn sweep(&self) {
        let paths: Vec<(String, String)> = self
            .path_instance
            .lock()
            .unwrap()
            .iter()
            .map(|(cas_path, instance)| (cas_path.clone(), instance.clone()))
            .collect();
        for (cas_path, instance) in paths {
            // A refused credential stops the requests (`CredentialBreaker`), not
            // the work in front of them: each record would still be read, and
            // its tags with it, before the publication saw the refusal. So the
            // spool is not read while the refusal holds, and one record probes
            // it once its window runs out. The breaker closes on any other
            // answer, and the next tick enqueues the rest. No client yet means
            // nothing was refused, and building one here could resolve the
            // endpoint on this thread.
            let gate = self
                .current_remote(&instance)
                .map_or(reapi::PublicationGate::Open, |remote| remote.publication_gate());
            let sweep = match gate {
                reapi::PublicationGate::Open => Sweep::Periodic,
                reapi::PublicationGate::ProbeDue => Sweep::Probe,
                reapi::PublicationGate::Refusing => continue,
            };
            self.sweep_path(&cas_path, &instance, sweep);
        }
    }

    /// Re-enqueues the publication records still spooled under one CAS path.
    fn sweep_path(&self, cas_path: &str, instance: &str, sweep: Sweep) {
        self.stalls.watch(cas_path, "sweeping the publication spool", || {
            self.sweep_spool(cas_path, instance, sweep)
        });
    }

    fn sweep_spool(&self, cas_path: &str, instance: &str, sweep: Sweep) {
        let spool = spool_dir(cas_path);
        let Ok(entries) = std::fs::read_dir(&spool) else {
            return;
        };
        let now = std::time::SystemTime::now();
        let mut expired = 0usize;
        let mut newest: Option<(std::time::SystemTime, String, PathBuf)> = None;
        for entry in entries.flatten() {
            let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
                continue;
            };
            // A sidecar is not a record. Publishing one would fail to decode
            // and delete it, throwing away the tags it exists to carry, and the
            // record beside it would then resolve live.
            if name.ends_with(TAGS_SUFFIX) {
                continue;
            }
            if sweep == Sweep::Everything {
                self.enqueue_spooled(cas_path, instance, &spool, &name, entry.path());
                continue;
            }
            let modified = entry.metadata().and_then(|metadata| metadata.modified()).ok();
            if record_expired(modified, now) {
                self.remove_spooled(&entry.path().to_string_lossy());
                expired += 1;
                continue;
            }
            match sweep {
                Sweep::Probe => {
                    let modified = modified.unwrap_or(std::time::UNIX_EPOCH);
                    if newest.as_ref().is_none_or(|(newest, _, _)| modified > *newest) {
                        newest = Some((modified, name, entry.path()));
                    }
                }
                _ => self.enqueue_spooled(cas_path, instance, &spool, &name, entry.path()),
            }
        }
        if let Some((_, name, path)) = newest {
            self.enqueue_spooled(cas_path, instance, &spool, &name, path);
        }
        if expired > 0 {
            crate::log_line(&format!(
                "proxy dropped {expired} publication record(s) under {cas_path} spooled for more than {}h",
                SPOOL_RECORD_MAX_AGE.as_secs() / 3600
            ));
        }
    }

    /// Enqueues one spooled record, reclaiming it first if a process that is
    /// gone had claimed it: claims are ours alone now.
    fn enqueue_spooled(
        &self,
        cas_path: &str,
        instance: &str,
        spool: &Path,
        name: &str,
        path: PathBuf,
    ) {
        let path = match name.split_once(".claim-") {
            Some((base, _)) => {
                let claimed = spool.join(format!("{base}.claim-{}", std::process::id()));
                if std::fs::rename(&path, &claimed).is_err() {
                    return;
                }
                claimed
            }
            None => path,
        };
        self.enqueue_publish(cas_path, instance, &path.to_string_lossy());
    }

    /// Waits for everything this machine recorded under `cas_path` to reach the
    /// remote, and reports how many records are still owed.
    ///
    /// Zero is a promote gate's green light. A runner folds its CAS store into
    /// the cache image it promotes as the account's master, and every host that
    /// later clones that master inherits its `key -> value` associations while
    /// its only repair path for an object the store does not hold is the remote.
    /// So an association whose blobs are still spooled here is one that no host
    /// can ever satisfy — and nothing retracts it (the llcas ABI has no delete,
    /// and re-putting the key with another value is refused), so it fails every
    /// later build of that key until the store generation rolls. An empty spool
    /// is what rules that out: a record is deleted only by a publication that
    /// succeeded.
    ///
    /// It sweeps before waiting because the plugin writes its record BEFORE
    /// notifying the proxy — a frontend that died between the two leaves one
    /// nothing has queued, and waiting on the pool alone would read that spool
    /// as drained. Then it waits on the publisher pool, which is machine-wide:
    /// a drain also waits out other instances' publications. That is deliberate
    /// rather than incidental — per-path accounting would have to track
    /// in-flight items by path, and the caller this exists for (a runner VM's
    /// teardown) has exactly one.
    ///
    /// `instance` is the already-resolved routing target. `None` means the path
    /// is unroutable, so nothing CAN be published and whatever is spooled is
    /// owed — the one case where "nothing queued" must not read as "nothing
    /// owed".
    ///
    /// Best-effort by nature, and no substitute for the read-side guard: a host
    /// that panics, or a job cancelled mid-upload, promotes without ever
    /// reaching this.
    fn drain_publications(
        &self,
        cas_path: &str,
        instance: Option<&str>,
        timeout: Duration,
    ) -> usize {
        let deadline = Instant::now() + timeout;
        // The common case: the job's publications drained while it was still
        // building, so teardown owes nothing and waits for nothing.
        let owed = spool_records(cas_path);
        if owed == 0 {
            return 0;
        }
        let Some(instance) = instance else {
            return owed;
        };
        loop {
            self.sweep_path(cas_path, instance, Sweep::Everything);
            self.publisher
                .wait_idle(deadline.saturating_duration_since(Instant::now()));
            let owed = spool_records(cas_path);
            let remaining = deadline.saturating_duration_since(Instant::now());
            if owed == 0 || remaining.is_zero() {
                return owed;
            }
            // A publication that failed keeps its record, and its retry is a
            // sweep away. Spending what is left of the budget on another attempt
            // beats parking on it: the alternative for the caller is the account
            // losing this job's entire warm image over one transient failure.
            std::thread::sleep(DRAIN_RETRY_BACKOFF.min(remaining));
        }
    }

    /// Finishes every upload this machine still owes, then waits for requests
    /// being handled, both within `budget`. Returns how many uploads are left, or
    /// `None` when the work did not return in time.
    pub fn finish_uploads(&'static self, budget: Duration) -> Option<usize> {
        let deadline = Instant::now() + budget;
        finish_within("cas-finish-uploads", budget + DRAIN_ANSWER_GRACE, move || {
            let paths: Vec<(String, String)> = self
                .path_instance
                .lock()
                .unwrap()
                .iter()
                .map(|(cas_path, instance)| (cas_path.clone(), instance.clone()))
                .collect();
            // Queued together before waiting on any, so a path that cannot
            // publish does not use up the budget before the others are tried.
            let mut owed = 0;
            let mut publishable = Vec::new();
            for (cas_path, instance) in paths {
                let refused = self.current_remote(&instance).is_some_and(|remote| {
                    remote.publication_gate() != reapi::PublicationGate::Open
                });
                if refused {
                    owed += spool_records(&cas_path);
                } else {
                    self.sweep_path(&cas_path, &instance, Sweep::Everything);
                    publishable.push((cas_path, instance));
                }
            }
            for (cas_path, instance) in publishable {
                let remaining = deadline.saturating_duration_since(Instant::now());
                owed += self.drain_publications(&cas_path, Some(&instance), remaining);
            }
            while Instant::now() < deadline
                && (self.requests.in_flight.load(Ordering::Acquire) != 0
                    || self.requests.control_in_flight.load(Ordering::Acquire) != 0)
            {
                std::thread::sleep(Duration::from_millis(100));
            }
            owed
        })
    }

    /// The instance a drain routes to, WITHOUT going through `resolve_instance`.
    /// That one is the seam where "a project is being built on this machine" is
    /// known, and it acts on the transition (trunk ingestion, registry persist).
    /// A drain is the opposite signal — the build is over — so it reads the
    /// mapping and leaves that machinery alone.
    fn drain_instance(&self, cas_path: &str, declared: &str) -> Option<String> {
        if !declared.is_empty() {
            return Some(declared.to_string());
        }
        self.path_instance.lock().unwrap().get(cas_path).cloned()
    }

    /// Refreshes the bearer only when it is within `lead` of its JWT expiry,
    /// keeping a long-lived proxy authenticated without re-auth'ing on a fixed
    /// cadence. Called every maintenance tick (cheap); a no-op in env-only (CI)
    /// mode or for opaque, non-expiring tokens.
    pub fn maintain_token(&self, lead: std::time::Duration) {
        self.tokens.refresh_if_expiring(lead);
        let remotes: Vec<_> = self
            .remotes
            .lock()
            .unwrap()
            .values()
            .map(|(_, remote)| remote.clone())
            .collect();
        for remote in remotes {
            remote.refresh_token(lead);
        }
    }

    /// Re-resolves the machine's cache endpoint, at most once per `interval`.
    ///
    /// The endpoint this process was launched with belongs to an account whose
    /// cache can be placed in another region. The region being left serves for
    /// a drain window and is then torn down, and its hostname goes out of DNS
    /// with it — so a proxy that never asks again eventually holds a name that
    /// resolves to nothing and turns every lookup into a local miss, reporting
    /// no error because a miss is a legitimate answer from a cache. Asking well
    /// inside the drain window means the move is picked up before anything
    /// fails, rather than recovered from afterwards.
    ///
    /// Resolved for an instance this proxy is already serving: the endpoint is
    /// per-account and every instance here shares it, so any known full handle
    /// answers the question. Before the first build there is none — and nothing
    /// depending on the answer either.
    ///
    /// A resolution that fails changes nothing. A CLI that is absent, logged
    /// out or offline says nothing about where the cache went, and dropping a
    /// working endpoint on its say-so would turn a local problem into a cold
    /// cache.
    pub fn refresh_endpoint(&self) {
        let Some(instance) = self.remotes.lock().unwrap().keys().next().cloned() else {
            // Nothing is being served, so nothing depends on the answer. First
            // sight of an instance resolves before binding a client to it.
            return;
        };
        self.ensure_endpoint_fresh(&instance);
    }

    /// Re-resolves the endpoint for `instance` unless it was resolved within
    /// `endpoint_resolution_interval`.
    ///
    /// The endpoint is per-account and every instance this proxy serves shares
    /// it, so any of them answers the question; the caller passes the one it
    /// has, which is what lets first sight resolve before there is anything in
    /// the client map to look one up from.
    ///
    /// Never called with a lock held: adopting a moved endpoint takes the
    /// client map.
    fn ensure_endpoint_fresh(&self, instance: &str) {
        let Some(fetch) = self.tokens.cli_fetch() else {
            return;
        };
        let now = crate::reapi::now_ms();
        if !self.claim_endpoint_resolution(now, self.endpoint_resolution_interval()) {
            return;
        }
        let resolution =
            crate::endpoint::resolve(&fetch.executable(), fetch.server_url.as_deref(), instance);
        self.record_resolution(resolution, || self.current_endpoint_reachable(instance));
    }

    fn record_resolution(
        &self,
        resolution: crate::endpoint::Resolution,
        current_reachable: impl FnOnce() -> bool,
    ) {
        if let crate::endpoint::Resolution::Endpoint(resolved) = resolution {
            self.consider_endpoint(&resolved, current_reachable);
        }
    }

    fn endpoint_resolution_interval(&self) -> Duration {
        if self.grpc_url.read().unwrap().is_empty() {
            ENDPOINT_ABSENT_INTERVAL
        } else if self.endpoint_candidate.lock().unwrap().is_some() {
            ENDPOINT_CONFIRM_INTERVAL
        } else {
            ENDPOINT_REFRESH_INTERVAL
        }
    }

    /// Applies a resolution through `endpoint_verdict`, returning whether the
    /// endpoint moved. No lock is held while `current_reachable` runs.
    fn consider_endpoint(
        &self,
        resolved: &crate::endpoint::ResolvedEndpoint,
        current_reachable: impl FnOnce() -> bool,
    ) -> bool {
        let current = self.grpc_url.read().unwrap().clone();
        let candidate = self.endpoint_candidate.lock().unwrap().clone();
        match endpoint_verdict(&current, resolved, candidate.as_deref(), current_reachable) {
            EndpointVerdict::Keep => {
                *self.endpoint_candidate.lock().unwrap() = None;
                false
            }
            EndpointVerdict::Confirm => {
                crate::log_line(&format!(
                    "proxy cache endpoint {current} kept while it serves; resolution preferred {}, confirming in {}s",
                    resolved.url,
                    ENDPOINT_CONFIRM_INTERVAL.as_secs()
                ));
                *self.endpoint_candidate.lock().unwrap() = Some(resolved.url.clone());
                false
            }
            EndpointVerdict::Move => {
                *self.endpoint_candidate.lock().unwrap() = None;
                self.adopt_endpoint(resolved.url.clone())
            }
        }
    }

    fn current_endpoint_reachable(&self, instance: &str) -> bool {
        let remote = self.current_remote(instance).unwrap_or_else(|| {
            Remote::new(
                RemoteConfig {
                    grpc_url: self.grpc_url.read().unwrap().clone(),
                    instance: reapi::reapi_instance(instance).to_string(),
                },
                self.tokens_for(instance),
            )
        });
        remote.reachable()
    }

    /// Whether this caller should do the resolution, stamping the attempt when
    /// it says yes.
    ///
    /// Stamped on the attempt rather than on success, so a CLI that is slow or
    /// failing is retried on the interval instead of on every request that
    /// finds the endpoint unresolved.
    fn claim_endpoint_resolution(&self, now: u64, interval: Duration) -> bool {
        let last = self.endpoint_resolved_at_ms.load(Ordering::Relaxed);
        if last != 0 && now.saturating_sub(last) < interval.as_millis() as u64 {
            return false;
        }
        self.endpoint_resolved_at_ms.store(now, Ordering::Relaxed);
        true
    }

    /// Points the proxy at `resolved`, returning whether it was a move.
    ///
    /// Both halves have to go together. The clients hold channels opened
    /// against the old address and would go on using them, so they are dropped
    /// here rather than left to fail on their own schedule; each rebuilds
    /// against the new endpoint on its next request. Keeping the old clients
    /// would mean the endpoint had changed in name only.
    fn adopt_endpoint(&self, resolved: String) -> bool {
        if resolved == *self.grpc_url.read().unwrap() {
            return false;
        }
        *self.grpc_url.write().unwrap() = resolved.clone();
        // Bumped before the clear, so a client published in the window between
        // them carries the superseded generation and is ignored rather than
        // surviving as the one entry the clear did not see.
        self.endpoint_generation.fetch_add(1, Ordering::AcqRel);
        self.remotes.lock().unwrap().clear();
        crate::log_line(&format!("proxy cache endpoint moved to {resolved}"));
        true
    }

    /// Queues a per-key-served manifest for a background re-publish (see
    /// `Proxy.view_refresh`). Inlined contents are stripped: the refresh only
    /// re-sends the llcas→blob mapping, and the blobs are already on the
    /// server (the per-key hit proved the entry serveable).
    fn queue_view_refresh(
        &self,
        remote: &Arc<Remote>,
        instance: &str,
        key: &[u8],
        manifest: &[ManifestEntry],
    ) {
        // A refresh is a write, and this one is ours, not the build's: nothing
        // the compiler asked for produced it. A machine told not to upload does
        // not get to write to the server because the proxy found reading
        // interesting, so the read-only case declines and pays the per-key round
        // trip it was always paying.
        if !self.upload_enabled(instance) {
            return;
        }
        let branch = self.resolve_branch(instance);
        let trunk = self.resolve_trunk(instance);
        let dedup: RefreshKey = (
            instance.to_string(),
            key.to_vec(),
            branch.clone(),
            trunk.clone(),
        );
        {
            let mut refreshed = self.view_refreshed.lock().unwrap();
            // Forget everything rather than refuse everything. A successful claim
            // is never removed, so this set is a lifetime history, and bounding
            // it the way the QUEUE is bounded meant that once a machine had
            // refreshed enough keys it would never refresh another one, however
            // empty the queue. Identity now includes the instance and the tags,
            // so a few large projects or a run of branches reach that sooner.
            //
            // Dropping the history costs at most a re-publish of something
            // already published, which the server damps.
            if refreshed.len() >= VIEW_REFRESH_HISTORY_MAX {
                refreshed.clear();
            }
            if !refreshed.insert(dedup.clone()) {
                return;
            }
        }
        let stripped: Vec<ManifestEntry> = manifest
            .iter()
            .map(|entry| ManifestEntry {
                llcas_digest: entry.llcas_digest.clone(),
                blob: entry.blob.clone(),
                contents: None,
            })
            .collect();
        let mut queue = self.view_refresh.lock().unwrap();
        if queue.len() < VIEW_REFRESH_MAX_QUEUE {
            queue.push_back(ViewRefresh {
                remote: remote.clone(),
                key: key.to_vec(),
                manifest: stripped,
                branch,
                trunk,
                dedup,
            });
        } else {
            // Claimed but not queued: hold the claim and this refresh never
            // happens and can never be asked for again.
            drop(queue);
            self.view_refreshed.lock().unwrap().remove(&dedup);
        }
    }

    /// Drains a batch of queued view refreshes, one small UpdateActionResult
    /// each. Best-effort: a failure drops the batch's remainder — the next
    /// cold build that pays the per-key round trip re-queues the key.
    pub fn refresh_view_keys(&self) {
        let mut sent = 0_usize;
        while sent < VIEW_REFRESH_PER_TICK {
            let Some(refresh) = self.view_refresh.lock().unwrap().pop_front() else {
                break;
            };
            // Carrying the tags of the build that took the hit is what makes this
            // the reclaim path. These entries are, by definition, outside the
            // trunk view, and this is often the only thing that will ever put one
            // back: sending no tags would re-attribute every one of them to
            // nobody, and an untagged entry is in NO trunk view, so trunk's own
            // keys would be dropped from it by the very act of reading them. With
            // the tags, a feature hit stays out and a trunk hit takes the entry
            // back.
            if refresh
                .remote
                .update_action(
                    &refresh.key,
                    &refresh.manifest,
                    refresh.branch.as_deref(),
                    refresh.trunk.as_deref(),
                )
                .is_err()
            {
                // Release the claim so a later hit can ask again. This item is
                // the one being dropped (the rest of the batch stays queued and
                // retries next tick, so their claims stand), and without letting
                // go of it, "the next cold build that pays the per-key round trip
                // re-queues the key" describes something that cannot happen: the
                // claim outlives the work and suppresses every later attempt.
                self.view_refreshed.lock().unwrap().remove(&refresh.dedup);
                break;
            }
            sent += 1;
        }
        if sent > 0 {
            let remaining = self.view_refresh.lock().unwrap().len();
            crate::log_line(&format!(
                "view refresh: {sent} keys re-published ({remaining} queued)"
            ));
        }
    }

    /// Kicks off snapshot fetches for every instance the persisted registry
    /// knows. Called once at proxy startup, so a machine's first build after
    /// a restart already has the snapshot (and its bulk warm) in flight
    /// instead of opening the fetch window mid-build — the fetch used to
    /// start on the first resolve, which put the transfer and the server's
    /// first index build inside the build the user was waiting on.
    pub fn prefetch_known_snapshots(&self) {
        let instances: std::collections::HashSet<String> = self
            .path_instance
            .lock()
            .unwrap()
            .values()
            .cloned()
            .collect();
        for instance in instances {
            let remote = self.remote_for(&instance);
            self.ensure_snapshot(&instance, &remote);
        }
    }

    /// Kicks off the instance's snapshot fetch on first sight, in the
    /// background — never on a resolve path. One fetch per proxy lifetime:
    /// entries published later resolve through the ordinary per-key path.
    fn ensure_snapshot(&self, instance: &str, remote: &Arc<Remote>) {
        // The one place a snapshot enters the map, so this is the whole of what
        // `PrefetchMode::Off` has to stop. Nothing downstream can run without a
        // snapshot: the refresh only plans deltas for instances already here,
        // the warm walks a snapshot's keys, and a fetch instruction gives up
        // immediately when no fetch is in flight rather than waiting one out.
        if prefetch_mode() == PrefetchMode::Off {
            return;
        }
        {
            let mut snapshots = self.snapshots.lock().unwrap();
            if snapshots.contains_key(instance) {
                return;
            }
            snapshots.insert(instance.to_string(), SnapshotState::Fetching);
        }
        let proxy: &'static Proxy = unsafe { &*(self as *const Proxy) };
        let instance = instance.to_string();
        let remote = remote.clone();
        std::thread::spawn(move || {
            let outcome = proxy.fetch_full_snapshot(&instance, &remote);
            proxy.snapshots.lock().unwrap().insert(instance, outcome);
        });
    }

    /// One full snapshot fetch + decode, returning the resulting state.
    fn fetch_full_snapshot(&self, instance: &str, remote: &Arc<Remote>) -> SnapshotState {
        match remote.get_snapshot(None, self.resolve_trunk(instance).as_deref()) {
            Ok(Some(bytes)) => match Snapshot::decode(&bytes) {
                Some(snapshot) => {
                    crate::log_line(&format!(
                        "snapshot: {} keys / {} nodes ({} bytes, watermark {}) for {instance}",
                        snapshot.keys.len(),
                        snapshot.nodes.len(),
                        bytes.len(),
                        snapshot.watermark,
                    ));
                    let snapshot = Arc::new(snapshot);
                    self.prematerialize_snapshot(instance, &snapshot);
                    SnapshotState::Ready {
                        snapshot,
                        full_at: Instant::now(),
                        refreshed_at: Instant::now(),
                        last_used: Instant::now(),
                    }
                }
                None => {
                    crate::log_line(&format!(
                        "snapshot: undecodable payload for {instance}; staying on the per-key path"
                    ));
                    SnapshotState::Absent {
                        checked: Instant::now(),
                        retry_after: SNAPSHOT_RETRY_INTERVAL,
                    }
                }
            },
            Ok(None) => SnapshotState::Absent {
                checked: Instant::now(),
                retry_after: SNAPSHOT_RETRY_INTERVAL,
            },
            Err(message) => {
                crate::log_line(&format!("snapshot fetch failed for {instance}: {message}"));
                SnapshotState::Absent {
                    checked: Instant::now(),
                    retry_after: SNAPSHOT_ERROR_RETRY_INTERVAL,
                }
            }
        }
    }

    /// Called from the maintenance loop: keeps Ready snapshots fresh with
    /// deltas (snapshot_delta_interval), replaces them wholesale on
    /// SNAPSHOT_FULL_INTERVAL (deltas only ADD; the full fetch re-applies the
    /// server's blob-presence gate after evictions), retries Absent after
    /// SNAPSHOT_RETRY_INTERVAL (the server may have been upgraded under this
    /// long-lived proxy), and BOUNDS the cache: instances idle past
    /// SNAPSHOT_IDLE_EVICT are dropped and the map is capped at
    /// SNAPSHOT_MAX_INSTANCES by evicting the least recently used.
    ///
    /// All of that fetching waits for a machine that is not busy (see
    /// `busy_reason`); the point of a refresh is to have the trunk ready for the
    /// *next* build, which makes it worth nothing and costly now if it lands in
    /// the middle of this one. An instance's FIRST snapshot is not this path
    /// (`ensure_snapshot` on demand, `prefetch_known_snapshots` at startup) and
    /// is never held off: it is what the build in front of us is waiting on.
    pub fn refresh_snapshots(&self) {
        let now = Instant::now();
        enum Plan {
            Delta { instance: String, watermark: u64 },
            Full { instance: String },
        }
        // Plan under the lock, fetch outside it.
        let mut plans: Vec<Plan> = Vec::new();
        {
            let mut snapshots = self.snapshots.lock().unwrap();
            snapshots.retain(|_, state| match state {
                SnapshotState::Ready { last_used, .. } => {
                    now.duration_since(*last_used) < SNAPSHOT_IDLE_EVICT
                }
                _ => true,
            });
            while snapshots.len() > SNAPSHOT_MAX_INSTANCES {
                let oldest = snapshots
                    .iter()
                    .filter_map(|(instance, state)| match state {
                        SnapshotState::Ready { last_used, .. } => {
                            Some((instance.clone(), *last_used))
                        }
                        _ => None,
                    })
                    .min_by_key(|(_, last_used)| *last_used)
                    .map(|(instance, _)| instance);
                let Some(oldest) = oldest else { break };
                snapshots.remove(&oldest);
            }
            for (instance, state) in snapshots.iter() {
                match state {
                    SnapshotState::Ready {
                        snapshot,
                        full_at,
                        refreshed_at,
                        ..
                    } => {
                        if now.duration_since(*full_at) > SNAPSHOT_FULL_INTERVAL {
                            plans.push(Plan::Full {
                                instance: instance.clone(),
                            });
                        } else if now.duration_since(*refreshed_at) > snapshot_delta_interval() {
                            plans.push(Plan::Delta {
                                instance: instance.clone(),
                                watermark: snapshot.watermark,
                            });
                        }
                    }
                    SnapshotState::Absent {
                        checked,
                        retry_after,
                    } if now.duration_since(*checked) > *retry_after => {
                        plans.push(Plan::Full {
                            instance: instance.clone(),
                        });
                    }
                    _ => {}
                }
            }
        }
        // Everything above is bookkeeping over what we already hold, so it runs
        // regardless; what follows fetches and ingests, so it waits for a free
        // machine. Checked only when something is actually due, both to keep the
        // held-off line honest and because a due refresh is the only thing the
        // wait costs: the next tick re-plans it, so nothing is dropped, it is
        // deferred. A machine that is never free simply keeps the view it has,
        // which costs hits and never correctness.
        if !plans.is_empty() {
            if let Some(reason) = self.busy_reason() {
                self.log_busy(&reason);
                return;
            }
        }
        for plan in plans {
            match plan {
                Plan::Full { instance } => {
                    let remote = self.remote_for(&instance);
                    let outcome = self.fetch_full_snapshot(&instance, &remote);
                    self.snapshots.lock().unwrap().insert(instance, outcome);
                }
                Plan::Delta {
                    instance,
                    watermark,
                } => {
                    let remote = self.remote_for(&instance);
                    let trunk = self.resolve_trunk(&instance);
                    match remote.get_snapshot(Some(watermark), trunk.as_deref()) {
                        Ok(Some(bytes)) => {
                            let Some(delta) = Snapshot::decode(&bytes) else {
                                continue;
                            };
                            let warm = {
                                let mut snapshots = self.snapshots.lock().unwrap();
                                let Some(SnapshotState::Ready {
                                    snapshot,
                                    refreshed_at,
                                    ..
                                }) = snapshots.get_mut(&instance)
                                else {
                                    continue;
                                };
                                *refreshed_at = now;
                                let mut updated = (**snapshot).clone();
                                // The server's delta cursor is inclusive (its
                                // millisecond versions are not unique), so
                                // boundary entries are re-sent every tick;
                                // only keys we do not already hold with the
                                // same manifest are new work.
                                let fresh: Vec<[u8; 32]> = delta
                                    .keys
                                    .keys()
                                    .filter(|hash| updated.manifest(hash) != delta.manifest(hash))
                                    .copied()
                                    .collect();
                                if fresh.is_empty() {
                                    // Still advance the echoed watermark.
                                    updated.watermark = updated.watermark.max(delta.watermark);
                                    *snapshot = Arc::new(updated);
                                    None
                                } else {
                                    crate::log_line(&format!(
                                        "snapshot delta: {} keys for {instance}",
                                        fresh.len()
                                    ));
                                    updated.merge(&delta);
                                    *snapshot = Arc::new(updated);
                                    let mut warm = delta;
                                    warm.keys.retain(|hash, _| fresh.contains(hash));
                                    warm.key_order.retain(|hash| fresh.contains(hash));
                                    Some(warm)
                                }
                            };
                            // Warm the new keys' content like the initial fetch.
                            if let Some(delta) = warm {
                                self.prematerialize_snapshot(&instance, &Arc::new(delta));
                            }
                        }
                        Ok(None) => {}
                        Err(message) => {
                            crate::log_line(&format!(
                                "snapshot delta fetch failed for {instance}: {message}"
                            ));
                        }
                    }
                }
            }
        }
    }

    /// The branch to attribute a publish to: the env override, then what setup
    /// recorded from the CI job's environment.
    ///
    /// Nothing derives this from the checkout. The snapshot is what trunk looks
    /// like as CI built it, so CI is the only publisher whose branch has to be
    /// right, and CI is exactly where a checkout cannot answer anyway, its HEAD
    /// being detached. Deleting the live derivation deleted a class of bug with
    /// it: a registered root could be moved, renamed, or shared by two worktrees
    /// of one project, and each of those quietly attributed a build to the wrong
    /// branch. None of it is reachable from a value the CI job told us about
    /// itself.
    fn resolve_branch(&self, instance: &str) -> Option<String> {
        if let Ok(branch) = std::env::var("TUIST_CAS_BRANCH") {
            if !branch.is_empty() {
                return Some(branch);
            }
        }
        self.source_context(instance).branch
    }

    /// The trunk to scope this instance's snapshot to: the env override, then the
    /// project's configured default branch. A server decision, never the
    /// checkout's `origin/HEAD`.
    fn resolve_trunk(&self, instance: &str) -> Option<String> {
        if let Ok(trunk) = std::env::var("TUIST_CAS_TRUNK_BRANCH") {
            if !trunk.is_empty() {
                return Some(trunk);
            }
        }
        self.source_context(instance).trunk
    }

    /// What setup recorded for the instance, memoized so a publish does not
    /// re-read the registry. The memo holds only while the sources file's
    /// fingerprint matches the one it was read under, and for at most
    /// GIT_CONTEXT_TTL, so a policy setup rewrites applies to the next
    /// publication and a project set up after this proxy started is picked up
    /// without a restart.
    fn source_context(&self, instance: &str) -> SourceBranches {
        // Taken before the read. A rename landing between the two then shows up
        // as a new fingerprint on the next call, instead of pairing the new
        // file's fingerprint with the old file's contents until the TTL runs out.
        let sources = self
            .registry_path
            .as_deref()
            .and_then(|path| sources_fingerprint(&sources_path_for(path)));
        {
            let cache = self.source_cache.lock().unwrap();
            if let Some(context) = cache.get(instance) {
                if context.sources == sources && context.read_at.elapsed() < GIT_CONTEXT_TTL {
                    return SourceBranches {
                        branch: context.ci_branch.clone(),
                        trunk: context.trunk.clone(),
                        upload: context.upload,
                        store_size_limit: context.store_size_limit,
                    };
                }
            }
        }
        let source = self.registered_source(instance);
        let trunk = source.as_ref().and_then(|source| source.trunk.clone());
        let branch = source.as_ref().and_then(|source| source.ci_branch.clone());
        // Unknown instance: nothing recorded, so nothing to withhold.
        let upload = source.as_ref().map(|source| source.upload).unwrap_or(true);
        let store_size_limit = source.as_ref().and_then(|source| source.store_size_limit);
        {
            let cache = self.source_cache.lock().unwrap();
            let changed = cache
                .get(instance)
                .map(|context| {
                    context.ci_branch != branch || context.trunk != trunk || context.upload != upload
                })
                .unwrap_or(true);
            if changed {
                crate::log_line(&format!(
                    "source context for {instance}: branch={branch:?} trunk={trunk:?} upload={upload}"
                ));
            }
        }
        self.source_cache.lock().unwrap().insert(
            instance.to_string(),
            SourceContext {
                read_at: Instant::now(),
                sources,
                trunk: trunk.clone(),
                ci_branch: branch.clone(),
                upload,
                store_size_limit,
            },
        );
        SourceBranches {
            branch,
            trunk,
            upload,
            store_size_limit,
        }
    }

    /// What setup registered for the instance, reloading the sources registry so
    /// a mapping written after startup is visible. Only runs when the memo in
    /// `source_context` is stale.
    fn registered_source(&self, instance: &str) -> Option<RegisteredSource> {
        let clone = |source: &RegisteredSource| RegisteredSource {
            trunk: source.trunk.clone(),
            ci_branch: source.ci_branch.clone(),
            upload: source.upload,
            store_size_limit: source.store_size_limit,
        };
        if let Some(path) = self.registry_path.as_deref() {
            match load_sources(&sources_path_for(path)) {
                Some(sources) => {
                    let source = sources.get(instance).map(clone);
                    *self.instance_sources.lock().unwrap() = sources;
                    source
                }
                // Unreadable: keep what we last saw rather than forgetting every
                // project's policy because one read lost a race with setup.
                None => self.instance_sources.lock().unwrap().get(instance).map(clone),
            }
        } else {
            self.instance_sources.lock().unwrap().get(instance).map(clone)
        }
    }

    /// Queues materialization of every graph the snapshot describes: bulk
    /// content warming with no keylog and no demand ordering. Resolves answer
    /// from the snapshot regardless and loads self-heal per object, so this only
    /// keeps the link busy so most loads find bytes already local. Once per
    /// snapshot fetch (i.e. per proxy lifetime per instance); after a mid-day
    /// wipe, demand-driven jobs and per-object self-heals carry
    /// re-materialization.
    ///
    /// Warms only the store the instance used last (`active_path`). Every
    /// checkout that builds an instance registers a store of its own, and
    /// warming each of them multiplied the downloads and the disk writes by
    /// their number and kept every one of them open and mapped, where a build
    /// uses one.
    fn prematerialize_snapshot(&self, instance: &str, snapshot: &Arc<Snapshot>) {
        // `Keys` buys the snapshot's breadth and declines to pull its bytes. The
        // budget below cannot express that: its zero means "no cap", and its
        // smallest honest value still warms a node, so the only way to fetch
        // nothing is not to start.
        if prefetch_mode() == PrefetchMode::Keys {
            return;
        }
        let Some(cas_path) = self.active_path(instance) else {
            return;
        };
        let Ok(state) = self.path_state(&cas_path) else {
            return;
        };
        // Restat before warming. Nothing else on this path is a resolve, so
        // without this a snapshot arriving after a wipe warms through a handle
        // bound to the deleted store: the fetches cost bandwidth, the stores land
        // where nothing reads them, and they hold the wiped directory's inodes on
        // disk. The resolve that eventually rebinds discards it all. One restat
        // per snapshot, not per key.
        if self.check_generation(state) {
            self.enqueue_warm(instance, snapshot, state);
            return;
        }
        // Released while idle, or being reopened. The warm is for the next build
        // on this store, so it runs once the store serves again, on a thread of
        // its own because an open can block.
        let proxy: &'static Proxy = unsafe { &*(self as *const Proxy) };
        let instance = instance.to_string();
        let snapshot = snapshot.clone();
        let spawned = std::thread::Builder::new()
            .name("cas-warm".into())
            .spawn(move || {
                if proxy.await_service(state) {
                    proxy.enqueue_warm(&instance, &snapshot, state);
                }
            });
        if let Err(error) = spawned {
            crate::log_line(&format!("snapshot warm could not start for {cas_path}: {error}"));
        }
    }

    /// The registered store an instance used last, of those still on disk.
    fn active_path(&self, instance: &str) -> Option<String> {
        let mut candidates: Vec<(Option<(u64, u64)>, String)> = {
            let routing = self.path_instance.lock().unwrap();
            let uses = self.path_uses.lock().unwrap();
            routing
                .iter()
                .filter(|(_, routed)| routed.as_str() == instance)
                .map(|(cas_path, _)| {
                    let used = uses.get(cas_path).map(|used| (used.at, used.revision));
                    (used, cas_path.clone())
                })
                .collect()
        };
        candidates.sort();
        candidates
            .into_iter()
            .rev()
            .map(|(_, cas_path)| cas_path)
            .find(|cas_path| !cas_dir_missing(cas_path))
    }

    /// Waits up to STORE_STALL_REPORT for a store to serve, starting the reopen
    /// of one that was released. Blocks, so only background threads call it.
    fn await_service(&self, state: &'static PathState) -> bool {
        let deadline = Instant::now() + STORE_STALL_REPORT;
        loop {
            if self.check_generation(state) {
                return true;
            }
            if Instant::now() >= deadline || cas_dir_missing(&state.cas_path) {
                return false;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    /// Queues the warm of `snapshot` into the store at `state`, which serves.
    fn enqueue_warm(&self, instance: &str, snapshot: &Snapshot, state: &'static PathState) {
        let cas_path = &state.cas_path;
        let remote = self.remote_for(instance);
        let observed = state.gen_counter.load(Ordering::SeqCst);
        // Warm newest-first (the wire order) and stop at the node budget:
        // a shared namespace's snapshot carries every project's history,
        // and warming all of it pulled ~6x this build's content over the
        // link the demand loads share (562s vs the 134s a right-sized
        // namespace measured). The budget covers a large build's closure;
        // everything past it stays resolvable and self-heals on demand.
        // With a trunk-scoped snapshot the closure IS the budget's target,
        // so full ingestion (the layer above key caching) warms all of it:
        // the scoping already bounds it to the trunk, not the whole polluted
        // namespace. Unscoped, or not yet a real build, keep the node budget.
        // The mode is necessarily Full here, the other two having stopped
        // above.
        let configured = if self.resolve_trunk(instance).is_some()
            && self.instance_active(instance)
        {
            0
        } else {
            prematerialize_max_nodes()
        };
        let mut budget = configured;
        let mut enqueued = 0usize;
        for key_hash in &snapshot.key_order {
            let Some(manifest) = snapshot.manifest(key_hash) else {
                continue;
            };
            if configured != 0 {
                budget = budget.saturating_sub(manifest.len());
            }
            let id = self.job_counter.fetch_add(1, Ordering::Relaxed);
            self.materialize_jobs.lock().unwrap().insert(
                id,
                MaterializeJob {
                    cas_path: cas_path.clone(),
                    remote: remote.clone(),
                    manifest,
                    observed,
                },
            );
            self.prematerializer.enqueue(id.to_be_bytes().to_vec());
            enqueued += 1;
            if configured != 0 && budget == 0 {
                break;
            }
        }
        if enqueued < snapshot.key_order.len() {
            crate::log_line(&format!(
                "snapshot warm capped for {instance}: {enqueued} newest of {} keys enqueued",
                snapshot.key_order.len()
            ));
        }
        if enqueued > 0 {
            // Drain watcher: logs when the warm's jobs have all been
            // processed, with wall time — the cost side of proactive
            // ingestion, and the bench's "ingested, off critical path"
            // gate. Watches the shared job map, so it reads drained only
            // once demand jobs are also quiet (fine: the warm phase
            // precedes any build).
            let proxy: &'static Proxy = unsafe { &*(self as *const Proxy) };
            let instance = instance.to_string();
            let started = Instant::now();
            std::thread::spawn(move || loop {
                std::thread::sleep(std::time::Duration::from_millis(500));
                if proxy.materialize_jobs.lock().unwrap().is_empty() {
                    crate::log_line(&format!(
                        "snapshot warm drained for {instance}: {enqueued} keys in {:.1}s",
                        started.elapsed().as_secs_f64()
                    ));
                    return;
                }
            });
        }
    }

    fn snapshot_ready(&self, instance: &str) -> Option<Arc<Snapshot>> {
        match self.snapshots.lock().unwrap().get_mut(instance) {
            Some(SnapshotState::Ready {
                snapshot,
                last_used,
                ..
            }) => {
                *last_used = Instant::now();
                Some(snapshot.clone())
            }
            _ => None,
        }
    }

    /// How long ago this instance's snapshot last had a FULL fetch, which is the
    /// only refresh that re-applies the server's eviction gate. `None` when
    /// there is no Ready snapshot to age.
    fn snapshot_full_fetch_age(&self, instance: &str) -> Option<Duration> {
        match self.snapshots.lock().unwrap().get(instance) {
            Some(SnapshotState::Ready { full_at, .. }) => Some(full_at.elapsed()),
            _ => None,
        }
    }

    /// Whether a snapshot that old may still answer resolves. Pure, and split
    /// out from the serving path so the policy is testable without a store on
    /// disk or a remote to talk to.
    ///
    /// `None` (no Ready snapshot) is not fresh: there is nothing to answer from,
    /// and the per-key path already handles that case.
    fn snapshot_may_serve(full_fetch_age: Option<Duration>) -> bool {
        full_fetch_age.is_some_and(|age| age <= SNAPSHOT_SERVE_MAX_AGE)
    }

    /// Whether this instance's stale snapshot is worth reporting, and claims the
    /// report if so. Split from the logging because that is the half a test can
    /// see: `log_line` writes to a file named by an env var, and mutating the
    /// environment races every other test in the binary.
    fn should_report_stale_snapshot(&self, instance: &str) -> bool {
        self.stale_snapshot_logged
            .lock()
            .unwrap()
            .insert(instance.to_string())
    }

    /// Takes out of service every Ready snapshot that advertises one of `nodes`,
    /// whose blobs the remote just answered as absent.
    ///
    /// A snapshot is a copy of the remote's action cache as of its fetch. An
    /// entry whose blobs were evicted since keeps resolving from it to a
    /// candidate the plugin cannot restore, so every such key misses without a
    /// lookup the analytics can see. The same key per key is answered by the
    /// server's presence gate as an ordinary miss, and the recompiled value is
    /// published again. The full refetch after `SNAPSHOT_STALE_RETRY_INTERVAL`
    /// brings back a view the server has gated.
    fn distrust_snapshots_advertising(&self, nodes: &[Vec<u8>]) {
        if nodes.is_empty() {
            return;
        }
        let mut distrusted = Vec::new();
        {
            let mut snapshots = self.snapshots.lock().unwrap();
            for (instance, state) in snapshots.iter_mut() {
                let SnapshotState::Ready { snapshot, .. } = state else {
                    continue;
                };
                if nodes
                    .iter()
                    .any(|node| snapshot.node_index.contains_key(node))
                {
                    *state = SnapshotState::Absent {
                        checked: Instant::now(),
                        retry_after: SNAPSHOT_STALE_RETRY_INTERVAL,
                    };
                    distrusted.push(instance.clone());
                }
            }
        }
        for instance in distrusted {
            crate::log_line(&format!(
                "snapshot for {instance} advertises blobs the remote no longer has; \
                 serving resolves per key until a full refetch in {}s",
                SNAPSHOT_STALE_RETRY_INTERVAL.as_secs()
            ));
        }
    }

    /// Says once per instance that its snapshot has aged out of serving. Worth a
    /// line: the effect is silent otherwise — resolves keep succeeding, just via
    /// a round trip each — so a refresh loop that stopped would surface only as
    /// "builds got slower" with nothing naming the cause.
    fn note_stale_snapshot(&self, instance: &str, age: Duration) {
        if self.should_report_stale_snapshot(instance) {
            crate::log_line(&format!(
                "snapshot for {instance} last fully fetched {}s ago (limit {}s); \
                 serving resolves per key until it refreshes",
                age.as_secs(),
                SNAPSHOT_SERVE_MAX_AGE.as_secs()
            ));
        }
    }

    /// Counts (and occasionally logs) a request that could not be routed to an
    /// instance. Logged on the first occurrence and every 1000th after.
    fn note_unprimed(&self, cas_path: &str) {
        let count = self.unprimed.fetch_add(1, Ordering::Relaxed) + 1;
        if count == 1 || count % 1000 == 0 {
            crate::log_line(&format!(
                "unprimed request #{count} for {cas_path}: no instance declared and none registered — \
                 answering local-only misses (is the build carrying its tuist-instance option or \
                 TUIST_CAS_ACCOUNT/TUIST_CAS_PROJECT?)"
            ));
        }
    }

    pub fn stats_line(&self) -> String {
        let paths = self.paths.lock().unwrap();
        let mut parts = Vec::new();
        for (path, state) in paths.iter() {
            parts.push(format!(
                "{}: resolves={} remote_hits={} snapshot_hits={} misses={} reopen_misses={} demand_fetched={} demand_fetched_bytes={} pending={} blobs={} inlined={} published={} incomplete_closures={} withheld_refused={} withheld_repaired={} prepares={} prepare_misses={} prepare_retained={} | ms action={} filter={} fetch={} decode={} store={} | us publish_local={} nodes_loaded={} shed={} | upload_waited={} upload_unwaited={} upload_wait_ms={}",
                path,
                state.stats_resolves.load(Ordering::Relaxed),
                state.stats_remote_hits.load(Ordering::Relaxed),
                state.stats_snapshot_hits.load(Ordering::Relaxed),
                state.stats_misses.load(Ordering::Relaxed),
                state.stats_reopen_misses.load(Ordering::Relaxed),
                state.stats_demand_fetched.load(Ordering::Relaxed),
                state.stats_demand_fetched_bytes.load(Ordering::Relaxed),
                state.pending_objects.lock().unwrap().len(),
                state.stats_blobs_fetched.load(Ordering::Relaxed),
                state.stats_blobs_inlined.load(Ordering::Relaxed),
                state.stats_published.load(Ordering::Relaxed),
                state.stats_incomplete_closures.load(Ordering::Relaxed),
                state.stats_withheld_roots_refused.load(Ordering::Relaxed),
                state.stats_withheld_roots_repaired.load(Ordering::Relaxed),
                state.stats_prepares.load(Ordering::Relaxed),
                state.stats_prepare_misses.load(Ordering::Relaxed),
                state.stats_prepare_retained.load(Ordering::Relaxed),
                state.ms_action.load(Ordering::Relaxed),
                state.ms_filter.load(Ordering::Relaxed),
                state.ms_fetch.load(Ordering::Relaxed),
                state.ms_decode.load(Ordering::Relaxed),
                state.ms_store.load(Ordering::Relaxed),
                state.us_publish_local.load(Ordering::Relaxed),
                state.stats_publish_nodes_loaded.load(Ordering::Relaxed),
                state.stats_publish_shed.load(Ordering::Relaxed),
                state.stats_upload_waited.load(Ordering::Relaxed),
                state.stats_upload_unwaited.load(Ordering::Relaxed),
                state.ms_upload_wait.load(Ordering::Relaxed),
            ));
        }
        drop(paths);
        for (instance, (_, remote)) in self.remotes.lock().unwrap().iter() {
            parts.push(format!("{instance}: batch_download_bytes={} reused_chunk_bytes={} skipped_lookups={} skipped_refused_credential={}",
                remote.downloaded_blob_bytes(), remote.reused_chunk_bytes(), remote.skipped_lookups(), remote.skipped_credential_requests()));
        }
        parts.join(" | ")
    }

    /// Why a DRAIN or PRUNE on `cas_path` was answered before it finished.
    fn unfinished_message(&self, cas_path: &str, operation: &str) -> String {
        match self.stalls.stalled_on(cas_path, Instant::now()) {
            Some((what, running_for)) => store_stall_message(cas_path, what, running_for),
            None => format!("the {operation} of {cas_path} did not finish in time and continues in the background"),
        }
    }

    /// Logs, once each, the store work that has been running past
    /// `STORE_STALL_REPORT`. Called every `STORE_STALL_CHECK_INTERVAL` from a
    /// thread of its own, since the maintenance loop does store work itself.
    pub fn report_stalled_store_work(&self) {
        for (cas_path, what, running_for) in self.stalls.take_stalls(Instant::now()) {
            crate::log_line(&store_stall_message(&cas_path, what, running_for));
        }
    }

    /// Called at the END of a maintenance pass, after sweeping publications.
    /// Spool I/O stays off the accept loop; any connection arriving while this
    /// checks the stores invalidates its authorization, even if already finished.
    pub fn allow_idle_upgrade(&self) {
        self.allow_idle_upgrade_at(self.epoch.elapsed());
    }

    fn allow_idle_upgrade_at(&self, elapsed: Duration) {
        self.upgrade_revision.store(0, Ordering::Release);
        let revision = self.request_revision.load(Ordering::Acquire);
        if elapsed.as_millis().saturating_sub(self.last_request_ms.load(Ordering::Acquire) as u128) < 30_000 {
            return;
        }
        if self.requests.in_flight.load(Ordering::Acquire) != 0
            || self.requests.control_in_flight.load(Ordering::Acquire) != 0
            || !self.stalls.running.lock().unwrap().is_empty()
            || !self.materialize_jobs.lock().unwrap().is_empty()
            || ![&self.publisher, &self.spool_cleaner, &self.materializer, &self.prematerializer]
                .iter().all(|pool| pool.wait_idle(Duration::ZERO))
        {
            return;
        }
        let paths: Vec<String> = self.path_instance.lock().unwrap().keys().cloned().collect();
        if paths.iter().all(|path| spool_is_empty(path)) {
            self.upgrade_revision.store(revision, Ordering::Release);
        }
    }

    fn can_exit_for_upgrade(&self) -> bool {
        self.can_exit_for_upgrade_at(self.epoch.elapsed())
    }

    fn can_exit_for_upgrade_at(&self, elapsed: Duration) -> bool {
        self.upgrade_revision.load(Ordering::Acquire) == self.request_revision.load(Ordering::Acquire)
            && self.requests.in_flight.load(Ordering::Acquire) == 0
            && self.requests.control_in_flight.load(Ordering::Acquire) == 0
            && elapsed.as_millis().saturating_sub(
                self.last_request_ms.load(Ordering::Acquire) as u128
            ) >= 30_000
    }

    /// Handles each connection on a thread of its own, at most
    /// `MAX_CONCURRENT_REQUESTS` at once. A connection past that, or one whose
    /// thread cannot start, is refused (see `refuse`) rather than queued:
    /// handlers that are not finishing would not finish for a queue either.
    pub fn serve(&'static self, listener: UnixListener) {
        listener.set_nonblocking(true).expect("nonblocking proxy listener");
        loop {
            let stream = match listener.accept() {
                Ok((stream, _)) => stream,
                Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                    // Only the accept loop can commit the exit: no request can be
                    // admitted between checking idleness and returning to launchd.
                    if self.can_exit_for_upgrade() {
                        return;
                    }
                    use std::os::fd::AsRawFd;
                    let mut descriptor = libc::pollfd {
                        fd: listener.as_raw_fd(), events: libc::POLLIN, revents: 0,
                    };
                    unsafe { libc::poll(&mut descriptor, 1, 1000); }
                    continue;
                }
                Err(_) => continue,
            };
            self.request_revision.fetch_add(1, Ordering::AcqRel);
            self.last_request_ms.store(self.epoch.elapsed().as_millis() as u64, Ordering::Release);
            let _ = stream.set_nonblocking(false);
            let Some(slot) = self.requests.acquire() else {
                self.refuse(stream, "at its limit");
                continue;
            };
            // Kept to answer on if the handler's thread cannot start.
            let spare = stream.try_clone();
            let spawned = std::thread::Builder::new()
                .name("cas-request".into())
                .spawn(move || {
                    let _slot = slot;
                    let _ = self.handle(stream);
                });
            if let (Err(error), Ok(spare)) = (spawned, spare) {
                self.refuse(spare, &format!("a request thread could not start: {error}"));
            }
        }
    }

    /// Answers a connection the proxy will not handle with STATUS_ERROR, which
    /// the plugin answers as a local miss and a waiting put with a plain
    /// publish, whose record stays spooled for the sweep. A DRAIN or PRUNE is
    /// handled anyway inside `MAX_CONCURRENT_CONTROL_REQUESTS`. Runs on the
    /// accept loop, so it reads for at most `REFUSED_REQUEST_READ_TIMEOUT`.
    ///
    /// The request is read before the answer is written, as for any request, so
    /// the client reads an answer instead of failing its write. A client slower
    /// than the timeout gets EPIPE, which the plugin's sockets report as an
    /// error rather than a SIGPIPE (`proxy_proto::suppress_sigpipe`), and which
    /// it also answers as a miss.
    fn refuse(&'static self, mut stream: UnixStream, reason: &str) {
        self.requests.note_refused(reason);
        let _ = stream.set_read_timeout(Some(REFUSED_REQUEST_READ_TIMEOUT));
        let _ = stream.set_write_timeout(Some(REFUSED_REQUEST_READ_TIMEOUT));
        let Ok(request) = read_request(&mut stream) else {
            return;
        };
        if matches!(request.op, OP_DRAIN | OP_PRUNE) {
            if let Some(slot) = self.requests.acquire_control() {
                let _ = stream.set_read_timeout(None);
                let _ = stream.set_write_timeout(None);
                let spare = stream.try_clone();
                let spawned = std::thread::Builder::new()
                    .name("cas-request".into())
                    .spawn(move || {
                        let _slot = slot;
                        let _ = self.dispatch(request, stream);
                    });
                match (spawned, spare) {
                    (Ok(_), _) => return,
                    (Err(_), Ok(spare)) => stream = spare,
                    (Err(_), Err(_)) => return,
                }
            }
        }
        let _ = write_response(&mut stream, STATUS_ERROR, SATURATED_ERROR.as_bytes());
    }

    fn handle(&'static self, mut stream: UnixStream) -> std::io::Result<()> {
        let request: Request = read_request(&mut stream)?;
        self.dispatch(request, stream)
    }

    /// Any client on the socket names the instance its request routes to, and
    /// that name becomes an argument of `tuist cache config` and a registry
    /// line. One that is not an `account/project` handle is treated as
    /// undeclared, so the request routes as an Xcode build that declares none.
    fn accept_declared_instance(&self, mut request: Request) -> Request {
        if request.instance.is_empty() || crate::token::is_full_handle(&request.instance) {
            return request;
        }
        let count = self.malformed_instances.fetch_add(1, Ordering::Relaxed) + 1;
        if count == 1 || count.is_multiple_of(1000) {
            crate::log_line(&format!(
                "request #{count} declared instance {:?}, which is not an account/project \
                 handle; routing it as undeclared",
                request.instance
            ));
        }
        request.instance.clear();
        request
    }

    fn dispatch(&'static self, request: Request, mut stream: UnixStream) -> std::io::Result<()> {
        let request = self.accept_declared_instance(request);
        // v1 has the same frame layout but cannot self-heal demand loads. Its
        // resolve path below materializes the closure before answering a hit.
        if !(1..=crate::proxy_proto::PROTOCOL_VERSION).contains(&request.version) {
            return write_response(
                &mut stream,
                STATUS_ERROR,
                b"proxy protocol version mismatch",
            );
        }
        match request.op {
            OP_RESOLVE => {
                let Some(instance) = self.resolve_instance(&request.cas_path, &request.instance)
                else {
                    // Unprimed ⌘B build: no instance to route to. Degrade to a
                    // miss so the compiler proceeds on the local CAS — but say
                    // so, since a build that lost its instance configuration
                    // looks identical and silently runs cache-less.
                    self.note_unprimed(&request.cas_path);
                    return write_response(&mut stream, STATUS_MISS, &[]);
                };
                let remote = self.remote_for(&instance);
                self.ensure_snapshot(&instance, &remote);
                // A snapshot answers from a copy of the remote's keyspace, so
                // its authority expires. Past the bound, stop serving from it
                // and let the key take the per-key path, which kura gates on
                // every call. Dropping it here rather than inside `resolve` also
                // suppresses the view refresh that a per-key hit would otherwise
                // queue: that refresh exists to re-rank a key that fell out of a
                // CURRENT view, which says nothing when the view is stale.
                let snapshot = self.snapshot_ready(&instance).filter(|_| {
                    let age = self.snapshot_full_fetch_age(&instance);
                    let fresh = Self::snapshot_may_serve(age);
                    if !fresh {
                        if let Some(age) = age {
                            self.note_stale_snapshot(&instance, age);
                        }
                    }
                    fresh
                });
                let outcome = self.path_state(&request.cas_path).and_then(|state| {
                    let value = self.resolve(&remote, &instance, state, &request.payload, snapshot.as_deref())?;
                    if request.version == 1 {
                        if let Some(value) = value {
                            return self.fetch_object(state, &request.cas_path, &instance, &value)
                                .map(|ready| ready.then_some(value));
                        }
                    }
                    Ok(value)
                });
                match outcome {
                    Ok(Some(value)) => write_response(&mut stream, STATUS_HIT, &value),
                    // A miss because store work on the path has not returned is
                    // answered as an error that names it, which the plugin still
                    // answers as a miss, and the build service reports in the
                    // build log. Logged once by `report_stalled_store_work`.
                    Ok(None) => match self.stalls.stalled_on(&request.cas_path, Instant::now()) {
                        Some((what, running_for)) => write_response(
                            &mut stream,
                            STATUS_ERROR,
                            store_stall_message(&request.cas_path, what, running_for).as_bytes(),
                        ),
                        None => write_response(&mut stream, STATUS_MISS, &[]),
                    },
                    Err(message) => {
                        crate::log_line(&format!("proxy resolve failed: {message}"));
                        write_response(&mut stream, STATUS_ERROR, message.as_bytes())
                    }
                }
            }
            OP_PUBLISH => {
                // Ack even when unprimed: the record stays spooled for a later
                // sweep once a build primes the instance.
                if let Some(instance) = self.resolve_instance(&request.cas_path, &request.instance)
                {
                    let record_path = String::from_utf8_lossy(&request.payload).into_owned();
                    self.enqueue_publish(&request.cas_path, &instance, &record_path);
                } else {
                    self.note_unprimed(&request.cas_path);
                }
                write_response(&mut stream, STATUS_HIT, &[])
            }
            OP_PUBLISH_WAIT => {
                let Some((millis, record_path)) = parse_publish_wait_payload(&request.payload) else {
                    return write_response(&mut stream, STATUS_ERROR, b"malformed publish wait");
                };
                let published = self.publish_and_wait(
                    &request.cas_path,
                    &request.instance,
                    &record_path,
                    upload_wait_budget(millis),
                );
                write_response(&mut stream, if published { STATUS_HIT } else { STATUS_MISS }, &[])
            }
            OP_DRAIN => {
                // The drain lists and renames spool files, which can block, so it
                // runs on a thread of its own and is answered at its budget.
                let timeout = drain_timeout(&request.payload);
                let instance = self.drain_instance(&request.cas_path, &request.instance);
                let cas_path = request.cas_path.clone();
                let drained = finish_within("cas-drain", timeout + DRAIN_ANSWER_GRACE, move || {
                    self.drain_publications(&cas_path, instance.as_deref(), timeout)
                });
                let Some(owed) = drained else {
                    let message = self.unfinished_message(&request.cas_path, "drain");
                    crate::log_line(&format!("proxy drain: {message}"));
                    return write_response(&mut stream, STATUS_ERROR, message.as_bytes());
                };
                if owed == 0 {
                    write_response(&mut stream, STATUS_HIT, &[])
                } else {
                    crate::log_line(&format!(
                        "proxy drain: {owed} publication(s) never reached the remote for {}",
                        request.cas_path
                    ));
                    write_response(&mut stream, STATUS_MISS, owed.to_string().as_bytes())
                }
            }
            OP_INVALIDATE => {
                // A prune emptied this path's on-disk CAS in place; drop our marks
                // so a resolve re-fetches. Only if we already track the path — an
                // unknown path has nothing cached, and we must not open a CAS
                // handle for it here. Bind first so the `paths` lock is released
                // before invalidating.
                let state = self.paths.lock().unwrap().get(&request.cas_path).copied();
                if let Some(state) = state {
                    state.invalidate();
                    state.publish_cache.lock().unwrap().clear();
                }
                write_response(&mut stream, STATUS_HIT, &[])
            }
            OP_PRUNE => {
                // A prune deletes files in the store's directory, which can
                // block, so it runs on a thread of its own and is answered
                // before the client stops reading.
                let cas_path = request.cas_path.clone();
                let limit = prune_limit(&request.payload);
                let pruned = finish_within("cas-prune", PRUNE_ANSWER_WITHIN, move || {
                    self.prune_ondisk(&cas_path, limit)
                });
                let Some(pruned) = pruned else {
                    let message = self.unfinished_message(&request.cas_path, "prune");
                    crate::log_line(&format!("proxy prune: {message}"));
                    return write_response(&mut stream, STATUS_ERROR, message.as_bytes());
                };
                match pruned {
                    Some(Ok(reclaimed)) => {
                        crate::log_line(&format!(
                            "proxy prune: reclaimed {reclaimed} bytes from {}",
                            request.cas_path
                        ));
                        write_response(&mut stream, STATUS_HIT, reclaimed.to_string().as_bytes())
                    }
                    Some(Err(message)) => {
                        crate::log_line(&format!(
                            "proxy prune failed for {}: {message}",
                            request.cas_path
                        ));
                        write_response(&mut stream, STATUS_ERROR, message.as_bytes())
                    }
                    // Not ours to hold, so not ours to rotate. The caller can do
                    // it with handles of its own.
                    None => write_response(&mut stream, STATUS_MISS, &[]),
                }
            }
            OP_FETCH_OBJECT | OP_PREPARE_ACTION => {
                // Bind the path when the request is routable: a proxy that
                // restarted under a persistent local action cache must still
                // produce pruned objects (fetch_object reconstructs the
                // instruction from the instance snapshot). An unroutable
                // request stays a miss without opening a CAS handle.
                //
                // The lookup MUST release the `paths` guard before the match
                // runs: a match scrutinee's temporary lives across every arm,
                // and the fallback arm re-enters `path_state` — a self-
                // deadlock on the non-reentrant `paths` mutex — and takes
                // `path_instance` while holding `paths`, inverting the
                // resolve path's lock order. One unroutable demand fetch
                // wedged the whole proxy permanently (165 threads parked,
                // every build on the machine silently degraded to cache-less
                // compiles).
                let known = self.paths.lock().unwrap().get(&request.cas_path).copied();
                let state = match known {
                    Some(state) => Ok(Some(state)),
                    None if self
                        .resolve_instance(&request.cas_path, &request.instance)
                        .is_some() =>
                    {
                        self.path_state(&request.cas_path).map(Some)
                    }
                    None => Ok(None),
                };
                let outcome = state.and_then(|state| match state {
                    Some(state) if request.op == OP_PREPARE_ACTION => self.prepare_action(
                        state,
                        &request.cas_path,
                        &request.instance,
                        &request.payload,
                    ),
                    Some(state) => self.fetch_object(
                        state,
                        &request.cas_path,
                        &request.instance,
                        &request.payload,
                    ),
                    None => Ok(false),
                });
                match outcome {
                    Ok(true) => write_response(&mut stream, STATUS_HIT, &[]),
                    Ok(false) => write_response(&mut stream, STATUS_MISS, &[]),
                    Err(message) => {
                        crate::log_line(&format!("proxy fetch_object failed: {message}"));
                        write_response(&mut stream, STATUS_ERROR, message.as_bytes())
                    }
                }
            }
            _ => write_response(&mut stream, STATUS_ERROR, b"bad op"),
        }
    }
}

/// An owned copy of `value`, or `None` when it is empty. Publisher items encode
/// an absent branch or trunk as a zero-length field.
fn non_empty(value: &str) -> Option<String> {
    (!value.is_empty()).then(|| value.to_owned())
}

/// Reads a `u16`-length-prefixed field from the front of `buf`, returning it
/// and the remainder. `None` if the buffer is truncated.
fn take_u16_field(buf: &[u8]) -> Option<(&[u8], &[u8])> {
    if buf.len() < 2 {
        return None;
    }
    let len = u16::from_be_bytes([buf[0], buf[1]]) as usize;
    let rest = &buf[2..];
    if rest.len() < len {
        return None;
    }
    Some((&rest[..len], &rest[len..]))
}

/// Loads the persisted registry: tab-separated `cas_path\tinstance` lines, one
/// per instance that has declared the path. Returns the routing map (the LAST
/// line for each path, which is also all a proxy that predates the other lines
/// reads) and every instance known per path.
fn load_registry(path: &Path) -> (HashMap<String, String>, HashMap<String, BTreeSet<String>>) {
    let mut routing = HashMap::new();
    let mut known: HashMap<String, BTreeSet<String>> = HashMap::new();
    if let Ok(body) = std::fs::read_to_string(path) {
        for line in body.lines() {
            if let Some((cas_path, instance)) = line
                .split_once('\t')
                .filter(|(_, instance)| crate::token::is_full_handle(instance))
            {
                routing.insert(cas_path.to_string(), instance.to_string());
                known
                    .entry(cas_path.to_string())
                    .or_default()
                    .insert(instance.to_string());
            }
        }
    }
    (routing, known)
}

/// Where each registered path's last use is written: `<registry>.used`, one
/// `cas_path\tseconds since the Unix epoch` line per path.
fn uses_path_for(registry: &Path) -> PathBuf {
    let mut path = registry.to_path_buf().into_os_string();
    path.push(".used");
    PathBuf::from(path)
}

fn load_path_uses(path: &Path) -> HashMap<String, PathUse> {
    let Ok(body) = std::fs::read_to_string(path) else {
        return HashMap::new();
    };
    body.lines()
        .filter_map(|line| {
            let (cas_path, at) = line.rsplit_once('\t')?;
            let at = at.parse().ok()?;
            Some((
                cas_path.to_string(),
                PathUse {
                    at,
                    recorded: at,
                    revision: 0,
                },
            ))
        })
        .collect()
}

fn note_use(uses: &mut HashMap<String, PathUse>, cas_path: &str, now: u64, revision: u64) {
    match uses.get_mut(cas_path) {
        Some(path_use) => {
            path_use.at = now;
            path_use.revision = revision;
        }
        None => {
            uses.insert(
                cas_path.to_string(),
                PathUse {
                    at: now,
                    recorded: 0,
                    revision,
                },
            );
        }
    }
}

/// Swaps `contents` in by renaming a staged copy over `path`, so a reader sees
/// the whole old file or the whole new one.
fn replace_file(path: &Path, contents: &str) -> std::io::Result<()> {
    let mut staged = path.as_os_str().to_owned();
    staged.push(format!(".{}.staged", std::process::id()));
    let staged = PathBuf::from(staged);
    std::fs::write(&staged, contents)
        .and_then(|()| std::fs::rename(&staged, path))
        .inspect_err(|_| {
            let _ = std::fs::remove_file(&staged);
        })
}

/// The sources registry sits next to the cas_path registry, written by
/// `tuist setup cache` (the only place that has the project's configuration).
/// `<registry>.sources`: a JSON object of instance -> `RegisteredSource`. JSON
/// because the writer is Swift and the reader is here, and a format each side
/// hand-rolls is one each side can drift on.
fn sources_path_for(registry: &Path) -> PathBuf {
    let mut path = registry.to_path_buf().into_os_string();
    path.push(".sources");
    PathBuf::from(path)
}

/// `None` when the registry could not be read at all, which is NOT the same as
/// an empty one: setup rewrites this file, and a read landing mid-rewrite would
/// otherwise turn every project on the machine into an unknown one. Unknown
/// means "no policy recorded", and the answer there has to be permissive, so a
/// transient read error would quietly hand an opted-out project an upload
/// window.
fn load_sources(path: &Path) -> Option<HashMap<String, RegisteredSource>> {
    let body = std::fs::read_to_string(path).ok()?;
    // A file torn or truncated under us reads as unreadable rather than as a
    // subset of the projects, which is the answer that matters: a project this
    // read forgot would come back as unknown, and unknown has to be allowed to
    // upload.
    serde_json::from_str(&body)
        .map_err(|error| {
            crate::log_line(&format!("sources registry at {}: {error}", path.display()));
            error
        })
        .ok()
}

/// Takes ownership of an llcas out-parameter error string, returning its text.
#[cfg(test)]
unsafe fn take_error(up: &'static Upstream, error: *mut std::ffi::c_char) -> Option<String> {
    if error.is_null() {
        return None;
    }
    let text = std::ffi::CStr::from_ptr(error).to_string_lossy().into_owned();
    (up.llcas_string_dispose)(error);
    Some(text)
}

/// Bytes a directory actually occupies on disk: ALLOCATED blocks, summed over
/// every regular file under it. This is what the volume's own `df` gauge counts,
/// and what `generation_sizes` measures each generation by.
///
/// Allocated and not logical length, because a live generation is SPARSE by a
/// wide margin: llcas preallocates its primary's mmap-backed files, so a store
/// holding nothing reports 25 GiB of `st_size` (a 16 GiB `v8.data`, an 8 GiB
/// `v8.index`, a 1 GiB `v3.actions`) while occupying 28 KiB. A generation that
/// is demoted gets truncated to its real size, so a logical-size reading would
/// also report a rotation as a huge "reclaim" that freed no disk at all.
///
/// Deliberately NOT `llcas_cas_get_ondisk_size` either: that reports only the
/// LIVE chain, so it reads flat across exactly the growth this measures -- 0.13
/// GiB reported against a 1.175 GiB directory, a 9x under-report. Nothing that
/// has to answer "how full is this volume" may be built on it.
fn directory_size(path: &str) -> u64 {
    use std::os::unix::fs::MetadataExt;
    fn walk(dir: &std::path::Path, total: &mut u64) {
        let Ok(entries) = std::fs::read_dir(dir) else { return };
        for entry in entries.flatten() {
            let Ok(kind) = entry.file_type() else { continue };
            if kind.is_dir() {
                walk(&entry.path(), total);
            } else if kind.is_file() {
                if let Ok(meta) = entry.metadata() {
                    // st_blocks is in 512-byte units regardless of the
                    // filesystem's own block size.
                    *total += meta.blocks() * 512;
                }
            }
        }
    }
    let mut total = 0;
    walk(std::path::Path::new(path), &mut total);
    total
}

/// Allocated bytes of each of the store's generation directories, keyed by name.
///
/// A prune is judged by which GENERATIONS it collected, not by the directory's
/// net size: the rotation that precedes it opens a new primary, whose own
/// preallocation lands in the same directory and hides what was freed. Measured
/// on a real store, a prune that deleted a whole generation reported a net
/// change of zero for exactly that reason. Sizes are captured before the prune
/// (a collected generation cannot be measured afterwards) and the reclaim is the
/// sum of the ones that are then gone.
fn generation_sizes(path: &str) -> HashMap<String, u64> {
    let Ok(entries) = std::fs::read_dir(path) else {
        return HashMap::new();
    };
    entries
        .flatten()
        .filter(|entry| entry.file_name().to_string_lossy().starts_with("v1."))
        .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_dir()))
        .map(|entry| {
            let name = entry.file_name().to_string_lossy().into_owned();
            let size = directory_size(&entry.path().to_string_lossy());
            (name, size)
        })
        .collect()
}

/// Bytes freed by the generations present in `before` that `path` no longer has.
fn reclaimed_bytes(path: &str, before: &HashMap<String, u64>) -> u64 {
    let after = generation_sizes(path);
    before
        .iter()
        .filter(|(name, _)| !after.contains_key(*name))
        .map(|(_, size)| size)
        .sum()
}

/// Refuses a path that is not a compilation-cache store, so `--drain` and
/// `--prune` cannot answer 0 for a path they did nothing to. A store holds
/// `v1.N` generation directories, or our publication spool before its first
/// generation; the directory Xcode is given as COMPILATION_CACHE_CAS_PATH holds
/// one store per lane (`plugin`, `builtin`, ...), which the error names.
pub fn check_store_path(cas_path: &str) -> Result<(), String> {
    let is_store = |path: &Path| {
        path.join("tuist-spool").is_dir()
            || std::fs::read_dir(path).is_ok_and(|entries| {
                entries.flatten().any(|entry| {
                    entry.file_name().to_string_lossy().starts_with("v1.")
                        && entry.file_type().is_ok_and(|kind| kind.is_dir())
                })
            })
    };
    let path = Path::new(cas_path);
    if is_store(path) {
        return Ok(());
    }
    let mut stores: Vec<String> = std::fs::read_dir(path)
        .map(|entries| {
            entries
                .flatten()
                .map(|entry| entry.path())
                .filter(|child| child.is_dir() && is_store(child))
                .map(|child| child.display().to_string())
                .collect()
        })
        .unwrap_or_default();
    stores.sort();
    Err(if stores.is_empty() {
        format!("{cas_path} is not a compilation-cache store: it holds no v1.N generation and no tuist-spool")
    } else {
        format!(
            "{cas_path} is not a compilation-cache store but holds the stores {}; pass each one",
            stores.join(", ")
        )
    })
}

/// What `prune_store` did to a store.
#[derive(Debug, PartialEq, Eq)]
pub struct StorePrune {
    pub reclaimed: u64,
    /// Another process held the store open, so it was not rotated.
    pub held_open: bool,
}

/// Prunes a store by rotating and collecting its `v1.N` generation directories
/// under the store's `lock`, the way llcas does, without opening it: an open needs room on the volume, and only reads a store in the
/// upstream plugin's own layout, which the compilers' stores and another Xcode's
/// are not.
pub fn prune_store(cas_path: &str, limit_bytes: u64) -> Result<StorePrune, String> {
    let before = generation_sizes(cas_path);
    let sizes = indexed_generation_sizes(&before);
    let lock = lock_store_exclusively(cas_path);
    let plan = plan_generations(&sizes, limit_bytes, lock.is_some());
    let generation = |index: u64| Path::new(cas_path).join(format!("v1.{index}"));
    let collect = |index: u64| {
        let path = generation(index);
        std::fs::remove_dir_all(&path)
            .map_err(|error| format!("could not collect {}: {error}", path.display()))
    };

    // Collected first, so a full volume has room for the new directory.
    for &index in plan.unreachable.iter().chain(&plan.demoted) {
        collect(index)?;
    }
    if let Some(next) = plan.rotate_to {
        let path = generation(next);
        std::os::unix::fs::DirBuilderExt::mode(&mut std::fs::DirBuilder::new(), 0o770)
            .create(&path)
            .map_err(|error| format!("could not start {}: {error}", path.display()))?;
    }

    let held_open = lock.is_none();
    drop(lock);
    Ok(StorePrune { reclaimed: reclaimed_bytes(cas_path, &before), held_open })
}

/// `None` while anything holds the store open: every handle holds its `lock`
/// shared.
fn lock_store_exclusively(cas_path: &str) -> Option<std::fs::File> {
    let lock = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .open(Path::new(cas_path).join("lock"))
        .ok()?;
    lock.try_lock().ok()?;
    Some(lock)
}

#[derive(Debug, Default, PartialEq, Eq)]
struct GenerationPlan {
    /// Below the newest two generations, so no handle reads them.
    unreachable: Vec<u64>,
    rotate_to: Option<u64>,
    /// Live generations taken off the chain.
    demoted: Vec<u64>,
}

/// Plans a prune from each generation's allocated bytes, keyed by index. With
/// the store to itself (`exclusive`), it rotates once the primary is past half
/// the limit, as llcas does, and also collects an upstream larger than the
/// store's whole allowance (twice the limit), which no later rotation can reach
/// on a full volume.
fn plan_generations(sizes: &BTreeMap<u64, u64>, limit_bytes: u64, exclusive: bool) -> GenerationPlan {
    let mut newest_first = sizes.iter().rev().map(|(index, size)| (*index, *size));
    let primary = newest_first.next();
    let mut upstream = newest_first.next();
    let mut plan = GenerationPlan {
        unreachable: newest_first.map(|(index, _)| index).rev().collect(),
        ..GenerationPlan::default()
    };
    let Some((primary_index, primary_size)) = primary else { return plan };
    if !exclusive || limit_bytes == 0 {
        return plan;
    }
    if primary_size > limit_bytes / 2 {
        plan.rotate_to = Some(primary_index + 1);
        plan.demoted.extend(upstream.map(|(index, _)| index));
        upstream = primary;
    }
    if let Some((index, size)) = upstream {
        if size > limit_bytes.saturating_mul(2) {
            plan.demoted.push(index);
        }
    }
    plan
}

/// Opens a handle on the store at `path`. Never on a directory that is gone:
/// the upstream open creates it, so the proxy would bring back, and then fill, a
/// store the user deleted. A compiler creates its store before it asks the
/// proxy anything, so every store a build uses exists.
unsafe fn open_cas(up: &'static Upstream, path: &str) -> Result<llcas_cas_t, String> {
    #[cfg(test)]
    assert!(
        tests::CAS_TEST_LOCK.get().is_some(),
        "tests opening an Apple CAS must use run_in_cas_subprocess"
    );
    if cas_dir_missing(path) {
        return Err(format!("{path} does not exist"));
    }
    let options = (up.llcas_cas_options_create)();
    let c_path = std::ffi::CString::new(path).map_err(|_| "bad cas path".to_string())?;
    (up.llcas_cas_options_set_client_version)(options, 0, 1);
    (up.llcas_cas_options_set_ondisk_path)(options, c_path.as_ptr());
    let mut error: *mut std::ffi::c_char = std::ptr::null_mut();
    let cas = (up.llcas_cas_create)(options, &mut error);
    (up.llcas_cas_options_dispose)(options);
    if cas.is_null() {
        let message = if error.is_null() {
            "cas_create failed".to_string()
        } else {
            let text = std::ffi::CStr::from_ptr(error)
                .to_string_lossy()
                .into_owned();
            (up.llcas_string_dispose)(error);
            text
        };
        return Err(message);
    }
    Ok(cas)
}

unsafe fn store_node(state: &PathState, node: &reapi::Node) -> Result<(), String> {
    // Held for the whole store: the ref objectids are only meaningful to the
    // handle that minted them, and a wipe must not swap it out mid-write.
    let cas_guard = state.cas.read().unwrap();
    let Some(OpenStore { up, cas }) = *cas_guard else { return Err("cas store is out of service".into()) };
    let mut ref_ids = Vec::with_capacity(node.refs.len());
    for reference in &node.refs {
        let digest = llcas_digest_t {
            data: reference.as_ptr(),
            size: reference.len(),
        };
        let mut id = llcas_objectid_t { opaque: 0 };
        let mut error: *mut std::ffi::c_char = std::ptr::null_mut();
        if (up.llcas_cas_get_objectid)(cas, digest, &mut id, &mut error) {
            if !error.is_null() {
                (up.llcas_string_dispose)(error);
            }
            return Err("objectid".into());
        }
        // Re-check on the handle that will perform the store: the proxy may
        // have rebound the path since its caller decided this node was ready.
        if !crate::local_graph_is_available(up, cas, id) {
            return Err("incomplete reference graph".into());
        }
        ref_ids.push(id);
    }
    let data = llcas_data_t {
        data: node.data.as_ptr() as *const std::ffi::c_void,
        size: node.data.len(),
    };
    let mut stored = llcas_objectid_t { opaque: 0 };
    let mut error: *mut std::ffi::c_char = std::ptr::null_mut();
    let failed = (up.llcas_cas_store_object)(
        cas,
        data,
        ref_ids.as_ptr(),
        ref_ids.len(),
        &mut stored,
        &mut error,
    );
    if failed {
        if !error.is_null() {
            (up.llcas_string_dispose)(error);
        }
        return Err("store".into());
    }
    Ok(())
}

/// The manifest for the value graph rooted at `root`, in visit order, plus the
/// encoded blob for every node THIS walk had to read (a memo hit yields `None`,
/// because the bytes are only needed for the nodes the remote turns out to be
/// missing and re-reading them then is cheaper than holding every closure in
/// memory).
///
/// Each node the memo does not already hold costs an `llcas_cas_load_object`,
/// and what that load costs depends on the on-disk store's state: once the
/// store crosses `COMPILATION_CACHE_LIMIT_SIZE` it enforces the limit by
/// starting a new generation and demoting the old one, and a load resolving in
/// a demoted generation copies the object forward. Measured on Xcode 26.5
/// (`tests/graph_retention.rs`), the same 41-node walk is ~1.5us against a
/// store that has not rotated and ~167us/key on the first pass after one.
///
/// Worth knowing and worth measuring (`us_publish_local`), but worth keeping in
/// proportion: 100x a number this size is still small against one RPC, and a
/// publication makes four. A walk cost is not a candidate explanation for a
/// `write_duration` regression measured in hundreds of milliseconds.
/// Node loading and compression with local-cost accounting. Every llcas read
/// a publication makes goes through here, because a publication makes them from
/// TWO places and the counters are worth nothing if they only see one: the walk
/// below reads each node it has not memoized, and the upload leg reads again for
/// any node the memo answered from cache that the remote then turns out to be
/// missing. That second read is local CAS latency sitting inside
/// `write_duration` exactly like the first, and accounting for only the first
/// would let the counters report no local work while the store was the thing
/// being slow, which is the one conclusion they exist to prevent.
fn encode_node_blob_accounted(
    state: &'static PathState,
    digest: &[u8],
    remote: &Remote,
    chunked: Option<bool>,
) -> Result<(Vec<u8>, Vec<Vec<u8>>, bool), String> {
    let started = Instant::now();
    let loaded = unsafe { read_node_frame(state, digest) };
    state
        .us_publish_local
        .fetch_add(started.elapsed().as_micros() as u64, Ordering::Relaxed);
    state
        .stats_publish_nodes_loaded
        .fetch_add(1, Ordering::Relaxed);
    let (frame, ref_digests) = loaded?;
    // Negotiation is network work, and must not inflate the local-store timer.
    let chunked = chunked.unwrap_or_else(|| remote.uses_chunked_compression(frame.len()));
    let started = Instant::now();
    let (blob, chunked) = reapi::compress_frame_for_transfer(&frame, chunked);
    state
        .us_publish_local
        .fetch_add(started.elapsed().as_micros() as u64, Ordering::Relaxed);
    if blob.is_empty() {
        return Err("failed to compress node".into());
    }
    Ok((blob, ref_digests, chunked))
}

/// The nodes among `absent` whose blobs the remote confirms it no longer holds.
///
/// A blob missing from a read is not proof of eviction: a node under memory
/// pressure refuses individual reads, and a partly refused batch comes back
/// without those blobs while the rest succeed. `FindMissingBlobs` answers
/// presence alone, so only what it names is gone. A failed query confirms
/// nothing.
fn confirmed_evicted(
    absent: &[(Vec<u8>, reapi::Digest)],
    find_missing: impl FnOnce(Vec<reapi::Digest>) -> Result<Vec<reapi::Digest>, String>,
) -> Vec<Vec<u8>> {
    if absent.is_empty() {
        return Vec::new();
    }
    let Ok(missing) = find_missing(absent.iter().map(|(_, blob)| blob.clone()).collect()) else {
        return Vec::new();
    };
    let missing: HashSet<(String, i64)> = missing
        .into_iter()
        .map(|digest| (digest.hash, digest.size_bytes))
        .collect();
    absent
        .iter()
        .filter(|(_, blob)| missing.contains(&(blob.hash.clone(), blob.size_bytes)))
        .map(|(node, _)| node.clone())
        .collect()
}

fn walk_closure(
    state: &'static PathState,
    root: &[u8],
    remote: &Remote,
) -> Result<(Vec<ManifestEntry>, Vec<(Option<Vec<u8>>, bool)>), String> {
    let mut entries: Vec<ManifestEntry> = Vec::new();
    let mut blobs: Vec<(Option<Vec<u8>>, bool)> = Vec::new();
    let mut visited = HashSet::new();
    let mut pending = VecDeque::from([root.to_vec()]);
    while let Some(digest) = pending.pop_front() {
        if !visited.insert(digest.clone()) {
            continue;
        }
        if let Some((blob_digest, children, chunked)) =
            state.publish_cache.lock().unwrap().get(&digest).cloned()
        {
            entries.push(ManifestEntry {
                llcas_digest: digest,
                blob: blob_digest,
                contents: None,
            });
            blobs.push((None, chunked));
            pending.extend(children);
            continue;
        }
        let (blob, children, chunked) = encode_node_blob_accounted(state, &digest, remote, None)?;
        let blob_digest = reapi::blob_digest(&blob);
        state.publish_cache.lock().unwrap().insert(
            digest.clone(),
            (blob_digest.clone(), children.clone(), chunked),
        );
        entries.push(ManifestEntry {
            llcas_digest: digest,
            blob: blob_digest,
            contents: None,
        });
        blobs.push((Some(blob), chunked));
        pending.extend(children);
    }
    Ok((entries, blobs))
}

unsafe fn read_node_frame(
    state: &PathState,
    digest: &[u8],
) -> Result<(Vec<u8>, Vec<Vec<u8>>), String> {
    // Held for the whole decode: the loaded object and every id/digest borrowed
    // out of it below belong to this handle, so a wipe must not dispose it here.
    let cas_guard = state.cas.read().unwrap();
    let Some(OpenStore { up, cas }) = *cas_guard else {
        return Err("cas store is out of service".into());
    };
    let digest_t = llcas_digest_t {
        data: digest.as_ptr(),
        size: digest.len(),
    };
    let mut id = llcas_objectid_t { opaque: 0 };
    let mut id_error: *mut std::ffi::c_char = std::ptr::null_mut();
    if (up.llcas_cas_get_objectid)(cas, digest_t, &mut id, &mut id_error) {
        if !id_error.is_null() {
            (up.llcas_string_dispose)(id_error);
        }
        return Err("objectid".into());
    }
    let mut loaded = llcas_loaded_object_t { opaque: 0 };
    let mut load_error: *mut std::ffi::c_char = std::ptr::null_mut();
    let result = (up.llcas_cas_load_object)(cas, id, &mut loaded, &mut load_error);
    if !load_error.is_null() {
        (up.llcas_string_dispose)(load_error);
    }
    if result != LLCAS_LOOKUP_RESULT_SUCCESS {
        return Err("local load".into());
    }
    let data = (up.llcas_loaded_object_get_data)(cas, loaded);
    let node_data = std::slice::from_raw_parts(data.data as *const u8, data.size);
    let refs = (up.llcas_loaded_object_get_refs)(cas, loaded);
    let count = (up.llcas_object_refs_get_count)(cas, refs);
    let mut ref_digests = Vec::with_capacity(count);
    for index in 0..count {
        let child = (up.llcas_object_refs_get_id)(cas, refs, index);
        let digest = (up.llcas_objectid_get_digest)(cas, child);
        ref_digests.push(std::slice::from_raw_parts(digest.data, digest.size).to_vec());
    }
    let frame = reapi::encode_frame(&ref_digests, node_data);
    Ok((frame, ref_digests))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    // Production workers require static state. A test subprocess gives every
    // leaked handle and worker a bounded lifetime, even if a test panics or a
    // reopen is still running. Serializing only these tests also bounds peak
    // mapped memory without removing concurrency inside the race tests.
    static CAS_TEST_RUN: Mutex<()> = Mutex::new(());
    pub(super) static CAS_TEST_LOCK: std::sync::OnceLock<std::fs::File> =
        std::sync::OnceLock::new();
    const CAS_TEST_CHILD: &str = "TUIST_CAS_TEST_CHILD";

    fn run_in_cas_subprocess() -> bool {
        let thread = std::thread::current();
        let name = thread.name().expect("a libtest test thread has a name");
        if std::env::var(CAS_TEST_CHILD).as_deref() == Ok(name) {
            // Keep the lock until process exit, after all mappings and worker
            // threads are gone. It also serializes independent cargo runs.
            CAS_TEST_LOCK.get_or_init(|| {
                let lock = std::fs::OpenOptions::new()
                    .create(true)
                    .truncate(false)
                    .write(true)
                    .open(std::env::temp_dir().join("tuist-cas-proxy-tests.lock"))
                    .expect("open CAS test lock");
                lock.lock().expect("lock CAS tests");
                lock
            });
            return false;
        }

        // Do not spawn a process for every waiting libtest thread.
        let _run = CAS_TEST_RUN
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let output = cas_test_command(name)
            .output()
            .expect("run isolated CAS test");
        let stdout = String::from_utf8_lossy(&output.stdout);
        let stderr = String::from_utf8_lossy(&output.stderr);
        assert!(
            output.status.success(),
            "{name}: {}\n{stdout}\n{stderr}",
            output.status
        );
        print!("{stdout}");
        eprint!("{stderr}");
        true
    }

    fn cas_test_command(name: &str) -> std::process::Command {
        let mut command = std::process::Command::new(std::env::current_exe().unwrap());
        command
            .args([
                "--exact",
                name,
                "--include-ignored",
                "--nocapture",
                "--test-threads=1",
            ])
            .env(CAS_TEST_CHILD, name);
        command
    }

    #[test]
    fn isolated_cas_tests_release_handles_on_success_and_panic() {
        let _run = CAS_TEST_RUN
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        for panic in [false, true] {
            let dir = TempCasDir::new("isolation-lifetime");
            let output = cas_test_command("proxy::tests::cas_lifetime_fixture")
                .env("TUIST_CAS_TEST_STORE", dir.path())
                .env("TUIST_CAS_TEST_PANIC", panic.to_string())
                .output()
                .unwrap();
            assert_eq!(
                output.status.success(),
                !panic,
                "{}\n{}",
                String::from_utf8_lossy(&output.stdout),
                String::from_utf8_lossy(&output.stderr)
            );
            if panic {
                assert!(String::from_utf8_lossy(&output.stderr).contains("injected CAS test panic"));
            }
            let lock = std::fs::File::options()
                .write(true)
                .open(dir.0.join("lock"))
                .unwrap();
            lock.try_lock()
                .expect("every helper and proxy handle must be closed after the test");
        }
    }

    #[test]
    #[ignore = "subprocess fixture for isolated_cas_tests_release_handles_on_success_and_panic"]
    fn cas_lifetime_fixture() {
        // Running all ignored tests directly should not require fixture input.
        let Ok(path) = std::env::var("TUIST_CAS_TEST_STORE") else {
            return;
        };
        if run_in_cas_subprocess() {
            return;
        }
        let state = path_state_for(&path);
        let digest = store_probe_object(state, b"mapped-test-object");
        let proxy_state = opened_path_state(test_proxy(), &path);
        assert!(proxy_state.load_present(&digest));
        let lock = std::fs::File::options()
            .write(true)
            .open(Path::new(&path).join("lock"))
            .unwrap();
        assert!(
            lock.try_lock().is_err(),
            "the child must still hold the store open"
        );
        if std::env::var("TUIST_CAS_TEST_PANIC").as_deref() == Ok("true") {
            panic!("injected CAS test panic");
        }
    }

    /// The churn-skip must not swallow the reclaim: a trunk build re-putting a
    /// value it already resolved may be republishing an entry that is still
    /// tagged with a feature branch, and only that publish pulls it into the
    /// trunk view.
    #[test]
    fn a_trunk_reput_is_never_dropped_as_churn() {
        // Feature, local (no branch), and fully untagged re-puts reclaim nothing
        // into trunk, so a value match is genuine churn.
        assert!(is_redundant_reput(Some("feature/x"), Some("main"), true));
        assert!(is_redundant_reput(None, Some("main"), true));
        assert!(is_redundant_reput(None, None, true));

        // A trunk publish (branch == trunk) is the reclaim path: even on a value
        // match it must reach `publish`, so it is never redundant.
        assert!(!is_redundant_reput(Some("main"), Some("main"), true));

        // A value mismatch is a genuine recompute and always publishes, trunk or
        // not.
        assert!(!is_redundant_reput(Some("feature/x"), Some("main"), false));
        assert!(!is_redundant_reput(Some("main"), Some("main"), false));
    }

    /// The two layers cost different orders of magnitude, so the middle state is
    /// the one CI runs on and the one this parse exists to keep reachable. A
    /// value that fell through to `Full` here would turn CI's one round trip
    /// into a full closure pull, which is the failure this pins.
    /// A snapshot's answer is only as good as the last time its copy of the
    /// remote's keyspace was gated, and only a FULL fetch re-gates it — deltas
    /// add and never remove. Past the bound it stops serving and keys take the
    /// per-key path, which kura gates on every call.
    #[test]
    fn a_snapshot_stops_serving_once_its_gate_is_stale() {
        assert!(Proxy::snapshot_may_serve(Some(Duration::from_secs(0))));
        assert!(Proxy::snapshot_may_serve(Some(SNAPSHOT_SERVE_MAX_AGE)));
        assert!(!Proxy::snapshot_may_serve(Some(
            SNAPSHOT_SERVE_MAX_AGE + Duration::from_secs(1)
        )));
        // Nothing to serve from is not "fresh"; the per-key path covers it.
        assert!(!Proxy::snapshot_may_serve(None));
        // A scheduled full refresh lands at SNAPSHOT_FULL_INTERVAL, so healthy
        // operation must never trip this. Tightening the bound below the cadence
        // would put every build on per-key round trips.
        assert!(
            SNAPSHOT_SERVE_MAX_AGE > SNAPSHOT_FULL_INTERVAL,
            "the bound must leave room for the refresh cadence meant to keep it fresh"
        );
    }

    /// The field choice is the substance, and it is the easy one to get wrong:
    /// age comes from the last FULL fetch, never the last delta. Deltas only
    /// ADD, so a view refreshed by deltas alone looks continuously fresh while
    /// never re-applying the server's eviction gate — which is precisely the
    /// state that serves keys the remote has dropped.
    #[test]
    fn a_snapshot_advertising_a_node_the_remote_lost_stops_serving() {
        let proxy = test_proxy();
        let snapshot = |node: &[u8]| SnapshotState::Ready {
            snapshot: Arc::new(Snapshot {
                nodes: Vec::new(),
                node_index: HashMap::from([(node.to_vec(), 0)]),
                keys: HashMap::new(),
                key_order: Vec::new(),
                watermark: 0,
            }),
            full_at: Instant::now(),
            refreshed_at: Instant::now(),
            last_used: Instant::now(),
        };
        proxy
            .snapshots
            .lock()
            .unwrap()
            .insert("tuist/stale".to_string(), snapshot(b"evicted-node"));
        proxy
            .snapshots
            .lock()
            .unwrap()
            .insert("tuist/other".to_string(), snapshot(b"live-node"));

        proxy.distrust_snapshots_advertising(&[b"evicted-node".to_vec()]);

        assert!(proxy.snapshot_ready("tuist/stale").is_none());
        assert!(matches!(
            proxy.snapshots.lock().unwrap().get("tuist/stale"),
            Some(SnapshotState::Absent { retry_after, .. })
                if *retry_after == SNAPSHOT_STALE_RETRY_INTERVAL
        ));
        assert!(
            proxy.snapshot_ready("tuist/other").is_some(),
            "a snapshot that does not advertise the lost node keeps serving"
        );
    }

    /// A partly refused batch read (RESOURCE_EXHAUSTED on some blobs) returns
    /// without them, like an eviction does. Only what the remote confirms
    /// missing may take a snapshot out of service.
    #[test]
    fn only_blobs_the_remote_confirms_missing_count_as_evicted() {
        let blob = |byte: u8| reapi::Digest {
            hash: format!("{byte:02x}").repeat(32),
            size_bytes: 7,
        };
        let absent = vec![
            (b"refused-node".to_vec(), blob(0x01)),
            (b"evicted-node".to_vec(), blob(0x02)),
        ];

        assert_eq!(
            confirmed_evicted(&absent, |asked| {
                assert_eq!(asked, vec![blob(0x01), blob(0x02)]);
                Ok(vec![blob(0x02)])
            }),
            vec![b"evicted-node".to_vec()]
        );
        assert!(
            confirmed_evicted(&absent, |_| Ok(Vec::new())).is_empty(),
            "blobs the remote still holds were refused, not evicted"
        );
        assert!(
            confirmed_evicted(&absent, |_| Err("unavailable".into())).is_empty(),
            "a failed presence query confirms nothing"
        );
    }

    #[test]
    fn snapshot_age_comes_from_the_full_fetch_not_the_delta() {
        let dir = std::env::temp_dir().join(format!("tuist-snapage-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).expect("temp dir");
        let registry = dir.join("registry");
        std::fs::write(
            sources_path_for(&registry),
            r#"{"tuist/writer":{"trunk":"main"}}"#,
        )
        .expect("write sources");
        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            String::new(),
            Some(registry),
            None,
        );

        // What a held-off refresh loop leaves behind: deltas kept landing, the
        // full re-gate did not.
        let stale = Instant::now()
            .checked_sub(SNAPSHOT_SERVE_MAX_AGE + Duration::from_secs(60))
            .expect("clock has enough history");
        proxy.snapshots.lock().unwrap().insert(
            "tuist/writer".to_string(),
            SnapshotState::Ready {
                snapshot: Arc::new(Snapshot {
                    nodes: Vec::new(),
                    node_index: HashMap::new(),
                    keys: HashMap::new(),
                    key_order: Vec::new(),
                    watermark: 0,
                }),
                full_at: stale,
                refreshed_at: Instant::now(),
                last_used: Instant::now(),
            },
        );

        let age = proxy
            .snapshot_full_fetch_age("tuist/writer")
            .expect("a Ready snapshot has an age");
        assert!(
            age > SNAPSHOT_SERVE_MAX_AGE,
            "reading `refreshed_at` instead of `full_at` would have called this fresh"
        );
        assert!(!Proxy::snapshot_may_serve(Some(age)));

        std::fs::remove_dir_all(&dir).ok();
    }

    /// One line per instance, not one per resolve: the condition persists for as
    /// long as the refresh stays stuck, and a warm build issues thousands of
    /// resolves through it.
    #[test]
    fn an_aged_out_snapshot_is_reported_once_per_instance() {
        let dir = std::env::temp_dir().join(format!("tuist-snaplog-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).expect("temp dir");
        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            String::new(),
            Some(dir.join("registry")),
            None,
        );

        assert!(
            proxy.should_report_stale_snapshot("tuist/writer"),
            "the first resolve through a stale view reports it"
        );
        for _ in 0..5 {
            assert!(
                !proxy.should_report_stale_snapshot("tuist/writer"),
                "and the thousands behind it in a warm build do not"
            );
        }
        assert!(
            proxy.should_report_stale_snapshot("tuist/other"),
            "a second instance is its own report"
        );

        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn prefetch_keys_is_its_own_mode_and_not_a_way_of_spelling_off() {
        assert_eq!(prefetch_mode_from(Some("keys")), PrefetchMode::Keys);
        assert_eq!(prefetch_mode_from(Some("KEYS")), PrefetchMode::Keys);
        assert_eq!(prefetch_mode_from(Some(" keys ")), PrefetchMode::Keys);

        for off in ["0", "off", "false", "no", "none", "OFF"] {
            assert_eq!(prefetch_mode_from(Some(off)), PrefetchMode::Off, "{off}");
        }

        // Unset is the default, and so is anything unrecognized: a typo must not
        // quietly turn caching down, which is the direction that costs a build.
        assert_eq!(prefetch_mode_from(None), PrefetchMode::Full);
        assert_eq!(prefetch_mode_from(Some("full")), PrefetchMode::Full);
        assert_eq!(prefetch_mode_from(Some("kyes")), PrefetchMode::Full);
        assert_eq!(prefetch_mode_from(Some("")), PrefetchMode::Full);
    }

    #[test]
    fn sources_registry_keeps_reading_entries_written_without_a_trunk() {
        let dir = std::env::temp_dir().join(format!("tuist-sources-{}", std::process::id()));
        std::fs::create_dir_all(&dir).expect("temp dir");
        let path = dir.join("registry.sources");
        // Row 1 is what a setup that reached the server writes; row 2 is a setup
        // that could not, so it knows the project but not its trunk. Both must
        // parse, and the bare row must leave the proxy unscoped rather than
        // dropping the project entirely, which would read as "no policy" and
        // hand an opted-out project an upload.
        std::fs::write(
            &path,
            r#"{"tuist/mastodon":{"trunk":"main"},"tuist/legacy":{}}"#,
        )
        .expect("write registry");

        let sources = load_sources(&path).expect("a readable registry parses");
        assert_eq!(sources.len(), 2);
        // Unreadable is not the same as empty, and the difference decides whether
        // an opted-out project keeps its policy: setup rewrites this file, and a
        // read landing mid-rewrite must not be mistaken for "no projects here".
        assert!(
            load_sources(&dir.join("does-not-exist")).is_none(),
            "a registry that cannot be read reports so, rather than reporting none"
        );
        let scoped = sources.get("tuist/mastodon").expect("scoped entry");
        assert_eq!(
            scoped.trunk.as_deref(),
            Some("main"),
            "the trunk is read from the third column, not the second"
        );
        let legacy = sources.get("tuist/legacy").expect("legacy entry");
        assert_eq!(legacy.trunk, None, "an absent trunk column is not a path");
        assert_eq!(
            scoped.ci_branch, None,
            "a registry written before the branch column carries no branch"
        );

        std::fs::remove_dir_all(&dir).ok();
    }

    /// Publishing is asynchronous and durable: a record is queued, then uploaded
    /// after the queue wait, the existence probe and the closure's transfers,
    /// which is typically after the build that produced it has exited. Resolving
    /// the tags at the upload would read whatever the registry says by then.
    ///
    /// A shared CI runner is where that bites: job A's still-draining outputs
    /// would be tagged with job B's branch, because B's setup rewrote the row A
    /// was accepted under.
    #[test]
    fn a_queued_publish_keeps_the_branch_it_was_accepted_on() {
        let dir = std::env::temp_dir().join(format!("tuist-publish-tag-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).expect("temp dir");
        let registry = dir.join("registry");
        let sources = sources_path_for(&registry);
        let record_branch = |branch: &str| {
            std::fs::write(
                &sources,
                format!(r#"{{"tuist/mastodon":{{"trunk":"main","branch":"{branch}"}}}}"#),
            )
            .expect("write sources");
        };
        record_branch("release/4.2");

        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            String::new(),
            Some(registry),
            None,
        );
        let captured: Arc<Mutex<Vec<Vec<u8>>>> = Arc::new(Mutex::new(Vec::new()));
        let sink = Arc::clone(&captured);
        // Replaces the publisher's real worker before any enqueue starts it, so
        // the queued items land here instead of being uploaded to a remote.
        proxy
            .publisher
            .configure(1, move |item| sink.lock().unwrap().push(item));

        proxy.enqueue_publish("/cas", "tuist/mastodon", "/spool/from-the-release-job");
        // The next job on this runner runs setup, which rewrites the row.
        record_branch("main");
        // The proxy would otherwise reuse the memoized context for the TTL;
        // expiring it is what the next job gets for free by taking longer.
        proxy.source_cache.lock().unwrap().clear();
        proxy.enqueue_publish("/cas", "tuist/mastodon", "/spool/from-the-main-job");

        proxy
            .publisher
            .drain_stop_timeout(std::time::Duration::from_secs(10));
        let items = captured.lock().unwrap();
        assert_eq!(items.len(), 2, "both records queued");
        let tags = |item: &[u8]| {
            let (_, rest) = take_u16_field(item).expect("instance");
            let (_, rest) = take_u16_field(rest).expect("cas path");
            let (branch, rest) = take_u16_field(rest).expect("branch");
            let (trunk, record) = take_u16_field(rest).expect("trunk");
            (
                String::from_utf8_lossy(branch).into_owned(),
                String::from_utf8_lossy(trunk).into_owned(),
                String::from_utf8_lossy(record).into_owned(),
            )
        };
        let (branch, trunk, record) = tags(&items[0]);
        assert_eq!(record, "/spool/from-the-release-job");
        assert_eq!(
            branch, "release/4.2",
            "the record keeps the branch it was accepted under, after the next \
             job on this runner rewrote the registry"
        );
        assert_eq!(trunk, "main");
        let (branch, trunk, record) = tags(&items[1]);
        assert_eq!(record, "/spool/from-the-main-job");
        assert_eq!(branch, "main", "a later record takes the new branch");
        assert_eq!(trunk, "main", "the trunk is the project's either way");

        drop(items);
        std::fs::remove_dir_all(&dir).ok();
    }

    /// A sweeper claims a record the producing build left behind, and it resolves
    /// tags at sweep time, long after that build is gone. The sidecar is what
    /// carries the answer forward: without it a record swept on the next job
    /// would be tagged with that job's branch.
    #[test]
    fn a_reswept_record_keeps_the_branch_that_produced_it() {
        let dir = std::env::temp_dir().join(format!("tuist-sidecar-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).expect("temp dir");
        let registry = dir.join("registry");
        let sources = sources_path_for(&registry);
        let record_branch = |branch: &str| {
            std::fs::write(
                &sources,
                format!(r#"{{"tuist/mastodon":{{"trunk":"main","branch":"{branch}"}}}}"#),
            )
            .expect("write sources");
        };
        record_branch("main");

        let cas_path = dir.join("cas");
        let spool = cas_path.join("tuist-spool");
        std::fs::create_dir_all(&spool).expect("spool");
        let record = spool.join("1234-0");
        std::fs::write(&record, b"record").expect("record");
        let record_path = record.to_string_lossy().into_owned();

        // The branch each publication is made under.
        let captured: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
        // One per proxy: a publisher is owned by the process that ran it, and
        // draining one stops it for good. Its worker binds the tags the way
        // `publish_item` does, then stops short of uploading.
        let start_proxy = || {
            let proxy = Proxy::new(
                "http://127.0.0.1:1".into(),
                crate::token::TokenProvider::from_env(),
                String::new(),
                Some(registry.clone()),
                None,
            );
            let sink = Arc::clone(&captured);
            proxy.publisher.configure(1, move |item| {
                let (_, rest) = take_u16_field(&item).expect("instance");
                let (cas_path, rest) = take_u16_field(rest).expect("cas path");
                let (branch, rest) = take_u16_field(rest).expect("branch");
                let (trunk, record) = take_u16_field(rest).expect("trunk");
                let accepted = (
                    String::from_utf8_lossy(branch).into_owned(),
                    String::from_utf8_lossy(trunk).into_owned(),
                );
                let (bound, _) = proxy.bind_tags(
                    &String::from_utf8_lossy(cas_path),
                    &String::from_utf8_lossy(record),
                    accepted,
                );
                sink.lock().unwrap().push(bound);
            });
            proxy
        };

        // The build hands us the record while the main job owns the registry.
        let producing = start_proxy();
        producing.enqueue_publish(&cas_path.to_string_lossy(), "tuist/mastodon", &record_path);
        producing
            .publisher
            .drain_stop_timeout(std::time::Duration::from_secs(10));
        assert!(
            spool.join("1234-0.tags").exists(),
            "publishing an accepted record writes its tags beside it"
        );

        // The next job on this runner runs setup, rewriting the registry, and a
        // later sweep finds the record still there. That sweep runs in a proxy
        // that never saw the build: a fresh process, so nothing but the sidecar
        // survives to tell it which branch produced this record.
        record_branch("feature/theirs");
        let sweeping = start_proxy();
        sweeping.enqueue_publish(&cas_path.to_string_lossy(), "tuist/mastodon", &record_path);
        sweeping
            .publisher
            .drain_stop_timeout(std::time::Duration::from_secs(10));

        let branches = captured.lock().unwrap();
        assert_eq!(branches.len(), 2);
        assert_eq!(branches[0], "main");
        assert_eq!(
            branches[1], "main",
            "the re-enqueued record keeps the branch that produced it, not the one \
             whose job happens to own the registry when it is swept"
        );

        drop(branches);
        std::fs::remove_dir_all(&dir).ok();
    }

    /// Builds a proxy whose publisher, instead of uploading, runs `publish` for
    /// each queued item — the seam the drain tests use to decide which records
    /// "reach the remote" and which are left behind.
    fn proxy_with_publisher<F>(registry: std::path::PathBuf, publish: F) -> &'static Proxy
    where
        F: Fn(&str) + Send + Sync + 'static,
    {
        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            String::new(),
            Some(registry),
            None,
        );
        proxy.publisher.configure(1, move |item| {
            let Some((_, rest)) = take_u16_field(&item) else { return };
            let Some((_, rest)) = take_u16_field(rest) else { return };
            let Some((_, rest)) = take_u16_field(rest) else { return };
            let Some((_, record_path)) = take_u16_field(rest) else { return };
            publish(&String::from_utf8_lossy(record_path));
        });
        proxy
    }

    fn drain_fixture(name: &str) -> (std::path::PathBuf, std::path::PathBuf) {
        let dir = std::env::temp_dir().join(format!("tuist-drain-{name}-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).expect("temp dir");
        let registry = dir.join("registry");
        std::fs::write(
            sources_path_for(&registry),
            r#"{"tuist/mastodon":{"trunk":"main","branch":"main"}}"#,
        )
        .expect("write sources");
        let spool = dir.join("cas").join("tuist-spool");
        std::fs::create_dir_all(&spool).expect("spool");
        (dir, registry)
    }

    /// The promote gate a runner's teardown stands on: has everything this job
    /// recorded actually reached the remote? A record is deleted ONLY by a
    /// successful publish, so an empty spool is the proof, and the drain is what
    /// waits for it rather than sampling it.
    #[test]
    fn a_drain_reports_a_spool_the_publisher_emptied_as_clean() {
        let (dir, registry) = drain_fixture("clean");
        let spool = dir.join("cas").join("tuist-spool");
        std::fs::write(spool.join("1234-0"), b"record").expect("record");
        std::fs::write(spool.join("1234-1"), b"record").expect("record");

        let proxy = proxy_with_publisher(registry, |record_path| remove_record(record_path));
        let remaining = proxy.drain_publications(
            &dir.join("cas").to_string_lossy(),
            Some("tuist/mastodon"),
            std::time::Duration::from_secs(10),
        );

        assert_eq!(remaining, 0);
        std::fs::remove_dir_all(&dir).ok();
    }

    /// A path that cannot publish must not use up the budget of the others, and
    /// what it leaves behind has to be reported.
    #[test]
    fn finishing_uploads_covers_every_path_when_one_cannot_publish() {
        let (dir, registry) = drain_fixture("finish");
        let proxy = proxy_with_publisher(registry, |record_path| {
            if !record_path.contains("/stuck/") {
                remove_record(record_path);
            }
        });
        for name in ["a", "stuck", "z"] {
            let spool = dir.join(name).join("tuist-spool");
            std::fs::create_dir_all(&spool).expect("spool");
            std::fs::write(spool.join("1234-0"), b"record").expect("record");
            proxy
                .path_instance
                .lock()
                .unwrap()
                .insert(dir.join(name).to_string_lossy().into_owned(), "tuist/mastodon".into());
        }

        assert_eq!(proxy.finish_uploads(Duration::from_secs(1)), Some(1));
        for (name, owed) in [("a", 0), ("stuck", 1), ("z", 0)] {
            assert_eq!(spool_records(&dir.join(name).to_string_lossy()), owed, "{name}");
        }
        std::fs::remove_dir_all(&dir).ok();
    }

    /// A publication the proxy could not send keeps its record, and the drain has
    /// to say so. Promoting that image anyway is the whole defect: every host
    /// that later clones the master inherits associations naming objects no kura
    /// holds, and nothing can retract them.
    #[test]
    fn a_drain_reports_the_records_publication_left_behind() {
        let (dir, registry) = drain_fixture("dirty");
        let spool = dir.join("cas").join("tuist-spool");
        std::fs::write(spool.join("1234-0"), b"published").expect("record");
        std::fs::write(spool.join("1234-1"), b"stuck").expect("record");

        // The publisher keeps the record whose upload failed, exactly as
        // `publish_item` does.
        let proxy = proxy_with_publisher(registry, |record_path| {
            if record_path.ends_with("1234-0") {
                remove_record(record_path);
            }
        });
        // A budget of a couple of retries: the drain re-sweeps a failed
        // publication until the caller's deadline, so a generous one here would
        // only make this test wait out the backoff.
        let remaining = proxy.drain_publications(
            &dir.join("cas").to_string_lossy(),
            Some("tuist/mastodon"),
            std::time::Duration::from_millis(2500),
        );

        assert_eq!(remaining, 1, "the record that never landed is still counted");
        std::fs::remove_dir_all(&dir).ok();
    }

    /// The plugin writes its record BEFORE notifying the proxy, so a frontend
    /// that exited without reaching the socket leaves one nothing has queued.
    /// Waiting on the pool alone would call that spool drained while its records
    /// sit there, so the drain sweeps first.
    #[test]
    fn a_drain_sweeps_records_the_proxy_was_never_notified_about() {
        let (dir, registry) = drain_fixture("unnotified");
        let spool = dir.join("cas").join("tuist-spool");
        std::fs::write(spool.join("1234-0"), b"never announced").expect("record");

        let published: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
        let seen = Arc::clone(&published);
        let proxy = proxy_with_publisher(registry, move |record_path| {
            seen.lock().unwrap().push(record_path.to_string());
            remove_record(record_path);
        });
        let remaining = proxy.drain_publications(
            &dir.join("cas").to_string_lossy(),
            Some("tuist/mastodon"),
            std::time::Duration::from_secs(10),
        );

        assert_eq!(remaining, 0);
        assert_eq!(
            published.lock().unwrap().len(),
            1,
            "the drain swept the record and published it"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    /// Without a routable instance there is nothing to publish TO, so records
    /// cannot have reached the remote — the drain must report them rather than
    /// read "nothing queued" as "nothing owed".
    #[test]
    fn a_drain_of_an_unroutable_path_reports_its_records_as_owed() {
        let (dir, registry) = drain_fixture("unrouted");
        let spool = dir.join("cas").join("tuist-spool");
        std::fs::write(spool.join("1234-0"), b"record").expect("record");

        let proxy = proxy_with_publisher(registry, |record_path| remove_record(record_path));
        let remaining = proxy.drain_publications(
            &dir.join("cas").to_string_lossy(),
            None,
            std::time::Duration::from_secs(10),
        );

        assert_eq!(remaining, 1);
        std::fs::remove_dir_all(&dir).ok();
    }

    /// A path that never published has no spool directory at all, which is the
    /// common case on a runner whose job used the builtin lane. It has to read as
    /// drained, or every such job would withhold its promote.
    #[test]
    fn a_path_that_never_published_drains_immediately() {
        let (dir, registry) = drain_fixture("empty");
        let proxy = proxy_with_publisher(registry, |record_path| remove_record(record_path));

        let remaining = proxy.drain_publications(
            &dir.join("never-built").to_string_lossy(),
            Some("tuist/mastodon"),
            std::time::Duration::from_secs(10),
        );

        assert_eq!(remaining, 0);
        std::fs::remove_dir_all(&dir).ok();
    }

    /// The wait is the caller's budget: the guest holds a VM (and its warm-pool
    /// slot) open for it. An absent or absurd value must not turn into an
    /// unbounded park on a proxy thread.
    #[test]
    fn a_drain_request_carries_a_bounded_timeout() {
        assert_eq!(
            drain_timeout(&5_000u32.to_be_bytes()),
            Duration::from_secs(5)
        );
        assert_eq!(drain_timeout(&[]), DRAIN_TIMEOUT_DEFAULT);
        assert_eq!(drain_timeout(&0u32.to_be_bytes()), DRAIN_TIMEOUT_DEFAULT);
        assert_eq!(drain_timeout(&u32::MAX.to_be_bytes()), DRAIN_TIMEOUT_MAX);
    }

    #[test]
    fn an_upload_wait_budget_is_bounded() {
        assert_eq!(upload_wait_budget(5_000), Duration::from_secs(5));
        assert_eq!(upload_wait_budget(0), UPLOAD_WAIT_DEFAULT);
        assert_eq!(upload_wait_budget(u32::MAX), UPLOAD_WAIT_MAX);
    }

    #[test]
    fn builds_wait_until_an_upload_stalls() {
        let breaker = UploadWaitBreaker::default();
        let admission = breaker.admit(1_000).expect("builds wait by default");
        assert_eq!(admission, UploadWaitAdmission::Closed);

        breaker.record(admission, UploadWaitOutcome::TimedOut, 1_000);

        assert_eq!(breaker.admit(1_001), None);
        assert_eq!(breaker.admit(1_000 + UPLOAD_WAIT_OPEN_MS - 1), None);
    }

    /// One failed upload is as likely to be its record as the remote, and not
    /// waiting costs a job its uploads, so it takes a run of them.
    #[test]
    fn builds_stop_waiting_after_a_run_of_failures_not_one() {
        let breaker = UploadWaitBreaker::default();
        for _ in 0..UPLOAD_WAIT_FAILURES_TO_OPEN - 1 {
            breaker.record(UploadWaitAdmission::Closed, UploadWaitOutcome::Failed, 1_000);
        }
        breaker.record(UploadWaitAdmission::Closed, UploadWaitOutcome::Published, 1_000);
        breaker.record(UploadWaitAdmission::Closed, UploadWaitOutcome::Failed, 1_000);
        assert_eq!(
            breaker.admit(1_000),
            Some(UploadWaitAdmission::Closed),
            "a success in between resets the run"
        );

        for _ in 0..UPLOAD_WAIT_FAILURES_TO_OPEN - 1 {
            breaker.record(UploadWaitAdmission::Closed, UploadWaitOutcome::Failed, 1_000);
        }
        assert_eq!(breaker.admit(1_000), None);
    }

    /// After the window one build waits, and the rest keep moving until its
    /// upload shows the remote is back. Letting all of them wait again would cost
    /// a stalled budget per compile, once per window, for as long as the outage.
    #[test]
    fn after_the_window_one_build_probes_and_its_result_decides() {
        let breaker = UploadWaitBreaker::default();
        breaker.record(UploadWaitAdmission::Closed, UploadWaitOutcome::TimedOut, 0);

        let reopened = UPLOAD_WAIT_OPEN_MS;
        let probe = breaker.admit(reopened).expect("the window has passed");
        assert_eq!(probe, UploadWaitAdmission::Probe);
        assert_eq!(breaker.admit(reopened), None, "only one probe at a time");

        breaker.record(probe, UploadWaitOutcome::Failed, reopened);
        assert_eq!(
            breaker.admit(reopened + 1),
            None,
            "a failed probe opens a fresh window"
        );

        let reopened = reopened + UPLOAD_WAIT_OPEN_MS;
        let probe = breaker.admit(reopened).expect("the second window has passed");
        breaker.record(probe, UploadWaitOutcome::Published, reopened);
        assert_eq!(breaker.admit(reopened), Some(UploadWaitAdmission::Closed));
        assert_eq!(breaker.admit(reopened), Some(UploadWaitAdmission::Closed));
    }

    /// A proxy over a real store at `dir/cas`, opened, whose publisher, instead
    /// of uploading, runs `publish` on each record path.
    fn waiting_proxy<F>(dir: &Path, publish: F) -> &'static Proxy
    where
        F: Fn(&str) + Send + Sync + 'static,
    {
        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            crate::upstream_path(),
            Some(dir.join("registry")),
            None,
        );
        proxy.publisher.configure(1, move |item| {
            let Some((_, rest)) = take_u16_field(&item) else { return };
            let Some((_, rest)) = take_u16_field(rest) else { return };
            let Some((_, rest)) = take_u16_field(rest) else { return };
            let Some((_, record_path)) = take_u16_field(rest) else { return };
            publish(&String::from_utf8_lossy(record_path));
        });
        opened_path_state(proxy, &dir.join("cas").to_string_lossy());
        proxy
    }

    /// A temp dir with a sources registry, a store path and a spooled record
    /// for `key`.
    fn upload_wait_fixture(name: &str, sources: &str) -> (PathBuf, String, String) {
        let dir = std::env::temp_dir().join(format!("tuist-upload-wait-{name}-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        let cas_path = dir.join("cas");
        let spool = cas_path.join("tuist-spool");
        std::fs::create_dir_all(&spool).expect("spool");
        std::fs::write(sources_path_for(&dir.join("registry")), sources).expect("sources");
        let record = spool.join("1234-0");
        std::fs::write(&record, record_body(b"key", b"value")).expect("record");
        (
            dir,
            cas_path.to_string_lossy().into_owned(),
            record.to_string_lossy().into_owned(),
        )
    }

    fn record_body(key: &[u8], value: &[u8]) -> Vec<u8> {
        let mut body = (key.len() as u16).to_be_bytes().to_vec();
        body.extend_from_slice(key);
        body.extend_from_slice(value);
        body
    }

    const UPLOADING: &str = r#"{"tuist/mastodon":{"trunk":"main","branch":"feature"}}"#;

    #[test]
    fn a_build_waits_until_its_record_is_published() {
        if run_in_cas_subprocess() {
            return;
        }
        let (dir, cas_path, record_path) = upload_wait_fixture("published", UPLOADING);
        let proxy = waiting_proxy(&dir, |record_path| {
            std::thread::sleep(Duration::from_millis(200));
            remove_record(record_path);
        });

        let started = Instant::now();
        let published = proxy.publish_and_wait(
            &cas_path,
            "tuist/mastodon",
            &record_path,
            Duration::from_secs(10),
        );

        assert!(published);
        assert!(started.elapsed() >= Duration::from_millis(200));
        let state = proxy.path_state(&cas_path).unwrap();
        assert_eq!(state.stats_upload_waited.load(Ordering::Relaxed), 1);
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn a_failed_upload_is_left_to_the_sweep() {
        if run_in_cas_subprocess() {
            return;
        }
        let (dir, cas_path, record_path) = upload_wait_fixture("failed", UPLOADING);
        let proxy = waiting_proxy(&dir, |_| {});

        let published = proxy.publish_and_wait(
            &cas_path,
            "tuist/mastodon",
            &record_path,
            Duration::from_secs(10),
        );

        assert!(!published);
        assert!(Path::new(&record_path).exists(), "the record stays for the sweep");
        let state = proxy.path_state(&cas_path).unwrap();
        assert_eq!(state.stats_upload_unwaited.load(Ordering::Relaxed), 1);
        std::fs::remove_dir_all(&dir).ok();
    }

    /// The build moves on at its budget, the upload keeps running, and the next
    /// builds stop waiting at all rather than each paying the budget again.
    #[test]
    fn a_stalled_upload_releases_the_build_and_the_ones_after_it() {
        if run_in_cas_subprocess() {
            return;
        }
        let (dir, cas_path, record_path) = upload_wait_fixture("stalled", UPLOADING);
        let (release, released) = std::sync::mpsc::channel::<()>();
        let released = Mutex::new(released);
        let proxy = waiting_proxy(&dir, move |record_path| {
            let _ = released.lock().unwrap().recv_timeout(Duration::from_secs(10));
            remove_record(record_path);
        });

        let started = Instant::now();
        assert!(!proxy.publish_and_wait(
            &cas_path,
            "tuist/mastodon",
            &record_path,
            Duration::from_millis(200),
        ));
        assert!(started.elapsed() < Duration::from_secs(5));

        let next_record = Path::new(&cas_path).join("tuist-spool").join("1234-1");
        std::fs::write(&next_record, record_body(b"other-key", b"value")).expect("record");
        let started = Instant::now();
        assert!(!proxy.publish_and_wait(
            &cas_path,
            "tuist/mastodon",
            &next_record.to_string_lossy(),
            Duration::from_secs(10),
        ));
        assert!(
            started.elapsed() < Duration::from_millis(150),
            "the next build did not wait"
        );

        release.send(()).unwrap();
        release.send(()).unwrap();
        let deadline = Instant::now() + Duration::from_secs(10);
        while Path::new(&record_path).exists() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(!Path::new(&record_path).exists(), "the stalled upload finished");
        std::fs::remove_dir_all(&dir).ok();
    }

    /// Compiles run in parallel, so a stall catches several puts mid-wait. Each
    /// running out its own budget would stagger the build's delay across all of
    /// them; the first timeout releases the rest.
    #[test]
    fn the_first_stalled_upload_releases_the_builds_already_waiting() {
        if run_in_cas_subprocess() {
            return;
        }
        let (dir, cas_path, record_path) = upload_wait_fixture("released", UPLOADING);
        let (release, released) = std::sync::mpsc::channel::<()>();
        let released = Mutex::new(released);
        let proxy = waiting_proxy(&dir, move |_| {
            let _ = released.lock().unwrap().recv_timeout(Duration::from_secs(10));
        });
        let other_record = Path::new(&cas_path).join("tuist-spool").join("1234-1");
        std::fs::write(&other_record, record_body(b"other-key", b"value")).expect("record");
        let other_record = other_record.to_string_lossy().into_owned();

        let started = Instant::now();
        let waiting = {
            let cas_path = cas_path.clone();
            std::thread::spawn(move || {
                proxy.publish_and_wait(&cas_path, "tuist/mastodon", &other_record, Duration::from_secs(10))
            })
        };
        std::thread::sleep(Duration::from_millis(50));
        assert!(!proxy.publish_and_wait(
            &cas_path,
            "tuist/mastodon",
            &record_path,
            Duration::from_millis(200),
        ));

        assert!(!waiting.join().unwrap());
        assert!(
            started.elapsed() < Duration::from_secs(2),
            "the build waiting with a 10s budget was released when the other one stalled"
        );
        release.send(()).unwrap();
        release.send(()).unwrap();
        std::fs::remove_dir_all(&dir).ok();
    }

    /// A sweep can hand the pool a record before its build asks to wait for it.
    /// That publication failing is one failure, not a stall: the build has to
    /// hear about it when it happens rather than wait out its budget.
    #[test]
    fn a_failed_publication_already_in_flight_ends_the_wait_as_a_failure() {
        if run_in_cas_subprocess() {
            return;
        }
        let (dir, cas_path, record_path) = upload_wait_fixture("in-flight", UPLOADING);
        let (entered_sender, entered) = std::sync::mpsc::channel();
        let (release, released) = std::sync::mpsc::channel::<()>();
        let released = Mutex::new(released);
        let proxy = waiting_proxy(&dir, move |_| {
            let _ = entered_sender.send(());
            let _ = released.lock().unwrap().recv_timeout(Duration::from_secs(10));
        });
        proxy.enqueue_publish(&cas_path, "tuist/mastodon", &record_path);
        entered.recv_timeout(Duration::from_secs(10)).expect("the pool took the record");

        let started = Instant::now();
        let waiting = {
            let (cas_path, record_path) = (cas_path.clone(), record_path.clone());
            std::thread::spawn(move || {
                proxy.publish_and_wait(&cas_path, "tuist/mastodon", &record_path, Duration::from_secs(5))
            })
        };
        std::thread::sleep(Duration::from_millis(100));
        release.send(()).unwrap();

        assert!(!waiting.join().unwrap());
        assert!(started.elapsed() < Duration::from_secs(2), "the wait ended with the publication");
        assert_eq!(
            proxy.upload_wait.admit(reapi::now_ms()),
            Some(UploadWaitAdmission::Closed),
            "one failure does not stop builds waiting"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    /// A record queued behind background work is published by the build waiting
    /// on it, not after the backlog ahead of it.
    #[test]
    fn a_queued_publication_is_taken_over_by_the_build_waiting_on_it() {
        if run_in_cas_subprocess() {
            return;
        }
        let (dir, cas_path, record_path) = upload_wait_fixture("queued", UPLOADING);
        let blocker = Path::new(&cas_path).join("tuist-spool").join("1234-9");
        std::fs::write(&blocker, record_body(b"blocker", b"value")).expect("record");
        let (entered_sender, entered) = std::sync::mpsc::channel();
        let (release, released) = std::sync::mpsc::channel::<()>();
        let released = Mutex::new(released);
        let proxy = waiting_proxy(&dir, move |record_path| {
            if record_path.ends_with("1234-9") {
                let _ = entered_sender.send(());
                let _ = released.lock().unwrap().recv_timeout(Duration::from_secs(10));
            }
            remove_record(record_path);
        });
        proxy.enqueue_publish(&cas_path, "tuist/mastodon", &blocker.to_string_lossy());
        entered.recv_timeout(Duration::from_secs(10)).expect("the pool's only worker is busy");
        proxy.enqueue_publish(&cas_path, "tuist/mastodon", &record_path);

        let started = Instant::now();
        assert!(proxy.publish_and_wait(
            &cas_path,
            "tuist/mastodon",
            &record_path,
            Duration::from_secs(2),
        ));
        assert!(started.elapsed() < Duration::from_secs(1));

        release.send(()).unwrap();
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn a_project_that_does_not_upload_owes_nothing() {
        if run_in_cas_subprocess() {
            return;
        }
        let (dir, cas_path, record_path) = upload_wait_fixture(
            "read-only",
            r#"{"tuist/mastodon":{"trunk":"main","upload":false}}"#,
        );
        let proxy = waiting_proxy(&dir, |_| panic!("nothing is published"));

        assert!(proxy.publish_and_wait(
            &cas_path,
            "tuist/mastodon",
            &record_path,
            Duration::from_secs(10),
        ));
        assert!(
            wait_until_gone(Path::new(&record_path)),
            "the record is removed in the background"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    /// The build service re-puts most keys its compilers already put. When the
    /// compiler's wait published the value, the re-put has no bytes to wait for.
    #[test]
    fn a_reput_of_a_published_value_does_not_wait() {
        if run_in_cas_subprocess() {
            return;
        }
        let (dir, cas_path, record_path) = upload_wait_fixture("reput", UPLOADING);
        let (release, released) = std::sync::mpsc::channel::<()>();
        let released = Mutex::new(released);
        let proxy = waiting_proxy(&dir, move |record_path| {
            let _ = released.lock().unwrap().recv_timeout(Duration::from_secs(10));
            remove_record(record_path);
        });
        proxy.resolve_instance(&cas_path, "tuist/mastodon");
        let state = proxy.path_state(&cas_path).unwrap();
        state
            .resolved
            .lock()
            .unwrap()
            .insert(b"key".to_vec(), Resolution::Hit(b"value".to_vec()));

        let started = Instant::now();
        assert!(proxy.publish_and_wait(
            &cas_path,
            "tuist/mastodon",
            &record_path,
            Duration::from_secs(10),
        ));
        assert!(started.elapsed() < Duration::from_millis(150));

        release.send(()).unwrap();
        assert!(proxy.publisher.wait_idle(Duration::from_secs(10)));
        assert!(
            !Path::new(&record_path).exists(),
            "the re-put still reached the publisher"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn an_unprimed_path_is_not_waited_on() {
        if run_in_cas_subprocess() {
            return;
        }
        let (dir, cas_path, record_path) = upload_wait_fixture("unprimed", UPLOADING);
        let proxy = waiting_proxy(&dir, |_| panic!("nowhere to publish to"));

        assert!(!proxy.publish_and_wait(&cas_path, "", &record_path, Duration::from_secs(10)));
        assert!(Path::new(&record_path).exists());
        std::fs::remove_dir_all(&dir).ok();
    }

    /// A sweeper claims a record by renaming it to `<base>.claim-<pid>`, so the
    /// sidecar has to be found from the claimed name too.
    #[test]
    fn a_claimed_record_still_finds_its_tags() {
        assert_eq!(tags_path("/spool/1234-0"), tags_path("/spool/1234-0.claim-9"));
        assert_eq!(
            tags_path("/spool/1234-0"),
            std::path::PathBuf::from("/spool/1234-0.tags")
        );
    }

    #[test]
    fn tags_round_trip_through_the_sidecar() {
        let encoded = encode_tags("feature/tags", "main");
        assert_eq!(
            decode_tags(&encoded),
            Some(("feature/tags".to_string(), "main".to_string()))
        );
        // An absent branch is the empty field, the same encoding the queue uses.
        assert_eq!(
            decode_tags(&encode_tags("", "main")),
            Some((String::new(), "main".to_string()))
        );
        assert_eq!(decode_tags(b"garbage"), None, "a torn write re-resolves");
    }

    /// The CI branch, which `tuist setup cache` records only from inside a CI job
    /// (the proxy is a launchd agent and never sees the provider's branch
    /// variable). Every field here is optional, so what this pins is that an
    /// absent one reads as its default rather than as its neighbour's value:
    /// setup writes only what it knows, and it usually does not know all three.
    #[test]
    fn sources_registry_defaults_every_field_setup_did_not_record() {
        let dir = std::env::temp_dir().join(format!("tuist-sources-ci-{}", std::process::id()));
        std::fs::create_dir_all(&dir).expect("temp dir");
        let path = dir.join("registry.sources");
        std::fs::write(
            &path,
            r#"{
                "tuist/ci":        {"trunk": "main", "branch": "feature/x"},
                "tuist/no-trunk":  {"branch": "feature/y"},
                "tuist/read-only": {"trunk": "main", "upload": false},
                "tuist/bounded":   {"trunk": "main", "storeSizeLimit": 1073741824},
                "tuist/newer":     {"trunk": "main", "something-we-do-not-know": 1},
                "tuist/dev":       {"trunk": "main"},
                "tuist/bare":      {}
            }"#,
        )
        .expect("write registry");

        let sources = load_sources(&path).expect("a readable registry parses");
        let ci = sources.get("tuist/ci").expect("ci entry");
        assert_eq!(ci.trunk.as_deref(), Some("main"));
        assert_eq!(ci.ci_branch.as_deref(), Some("feature/x"));
        assert!(ci.upload, "an absent upload is permissive");

        // A branch without a trunk. Setup records these separately (the trunk is
        // the server's answer, the branch the job's), so either can be missing.
        let no_trunk = sources.get("tuist/no-trunk").expect("no-trunk entry");
        assert_eq!(no_trunk.trunk, None);
        assert_eq!(no_trunk.ci_branch.as_deref(), Some("feature/y"));

        assert!(!sources.get("tuist/read-only").expect("read-only entry").upload);

        // A setup newer than this proxy: unknown fields are ignored rather than
        // failing the whole file, which would take every project's policy with it.
        let newer = sources.get("tuist/newer").expect("newer entry");
        assert_eq!(newer.trunk.as_deref(), Some("main"));

        let dev = sources.get("tuist/dev").expect("dev entry");
        assert_eq!(
            dev.ci_branch, None,
            "off CI nothing records a branch, so a developer's publishes stay untagged"
        );

        let bare = sources.get("tuist/bare").expect("bare entry");
        assert_eq!(bare.trunk, None);
        assert_eq!(bare.ci_branch, None);
        assert!(bare.upload, "nothing recorded is nothing to withhold");
        assert_eq!(bare.store_size_limit, None, "nothing recorded is no limit");

        let bounded = sources.get("tuist/bounded").expect("bounded entry");
        assert_eq!(bounded.store_size_limit, Some(1024 * 1024 * 1024));

        // Unreadable is not the same as empty: a project this read forgot would
        // come back as unknown, and unknown has to be allowed to upload.
        std::fs::write(&path, "{not json").expect("write garbage");
        assert!(
            load_sources(&path).is_none(),
            "a registry that cannot be decoded reports so, rather than reporting none"
        );

        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn snapshot_decodes_the_server_wire_format() {
        // Hand-encode kura's format: two nodes, one key referencing both
        // (root first).
        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"TSNP");
        bytes.push(2);
        bytes.extend_from_slice(&777u64.to_le_bytes());
        bytes.extend_from_slice(&2u32.to_le_bytes());
        for (llcas, blob_byte, size) in [(vec![0xAAu8, 0xBB], 7u8, 10u64), (vec![0xCC], 8, 20)] {
            bytes.push(llcas.len() as u8);
            bytes.extend_from_slice(&llcas);
            bytes.extend_from_slice(&[blob_byte; 32]);
            bytes.extend_from_slice(&size.to_le_bytes());
        }
        bytes.extend_from_slice(&1u32.to_le_bytes());
        bytes.extend_from_slice(&[5u8; 32]);
        bytes.extend_from_slice(&2u32.to_le_bytes());
        bytes.extend_from_slice(&1u32.to_le_bytes());
        bytes.extend_from_slice(&0u32.to_le_bytes());

        let snapshot = Snapshot::decode(&bytes).expect("decodes");
        assert_eq!(snapshot.watermark, 777);
        let manifest = snapshot.manifest(&[5u8; 32]).expect("key present");
        assert_eq!(manifest.len(), 2);
        // Root = the key's first node (index 1 = the [0xCC] node).
        assert_eq!(manifest[0].llcas_digest, vec![0xCC]);
        assert_eq!(manifest[0].blob.size_bytes, 20);
        assert_eq!(manifest[1].llcas_digest, vec![0xAA, 0xBB]);
        assert!(manifest.iter().all(|entry| entry.contents.is_none()));
        assert!(snapshot.manifest(&[6u8; 32]).is_none());
        // The per-node lookup fetch_object's snapshot fallback uses: llcas
        // digest -> the node's blob digest.
        let index = *snapshot
            .node_index
            .get(&vec![0xCCu8])
            .expect("node indexed");
        assert_eq!(snapshot.nodes[index as usize].1.size_bytes, 20);
        assert!(!snapshot.node_index.contains_key(&vec![0xFFu8]));

        // Structural violations refuse to decode rather than misparse.
        assert!(Snapshot::decode(&bytes[..bytes.len() - 1]).is_none());
        let mut bad_index = bytes.clone();
        let at = bad_index.len() - 4;
        bad_index[at..].copy_from_slice(&9u32.to_le_bytes());
        assert!(Snapshot::decode(&bad_index).is_none());

        // A delta merges by llcas digest: shared nodes dedup, new keys land,
        // the watermark advances.
        let mut delta_bytes = Vec::new();
        delta_bytes.extend_from_slice(b"TSNP");
        delta_bytes.push(2);
        delta_bytes.extend_from_slice(&900u64.to_le_bytes());
        delta_bytes.extend_from_slice(&2u32.to_le_bytes());
        for (llcas, blob_byte, size) in [(vec![0xEEu8], 3u8, 40u64), (vec![0xCC], 8, 20)] {
            delta_bytes.push(llcas.len() as u8);
            delta_bytes.extend_from_slice(&llcas);
            delta_bytes.extend_from_slice(&[blob_byte; 32]);
            delta_bytes.extend_from_slice(&size.to_le_bytes());
        }
        delta_bytes.extend_from_slice(&1u32.to_le_bytes());
        delta_bytes.extend_from_slice(&[9u8; 32]);
        delta_bytes.extend_from_slice(&2u32.to_le_bytes());
        delta_bytes.extend_from_slice(&0u32.to_le_bytes());
        delta_bytes.extend_from_slice(&1u32.to_le_bytes());
        let delta = Snapshot::decode(&delta_bytes).expect("delta decodes");
        let mut merged = snapshot.clone();
        merged.merge(&delta);
        assert_eq!(merged.watermark, 900);
        assert_eq!(merged.nodes.len(), 3, "shared [0xCC] node deduplicated");
        let new_key = merged.manifest(&[9u8; 32]).expect("delta key present");
        assert_eq!(new_key[0].llcas_digest, vec![0xEE]);
        assert_eq!(new_key[1].llcas_digest, vec![0xCC]);
        assert!(merged.manifest(&[5u8; 32]).is_some(), "existing key kept");
        // Wire order is the warm priority (the server encodes newest-first),
        // and merged delta keys — the newest — move to the front of it.
        assert_eq!(snapshot.key_order, vec![[5u8; 32]]);
        assert_eq!(merged.key_order, vec![[9u8; 32], [5u8; 32]]);
    }

    #[test]
    fn snapshot_decodes_the_compressed_envelope() {
        // A minimal valid TSNP body: one node, one key referencing it.
        let mut body = Vec::new();
        body.extend_from_slice(b"TSNP");
        body.push(2);
        body.extend_from_slice(&555u64.to_le_bytes());
        body.extend_from_slice(&1u32.to_le_bytes());
        body.push(1);
        body.push(0xAB);
        body.extend_from_slice(&[7u8; 32]);
        body.extend_from_slice(&10u64.to_le_bytes());
        body.extend_from_slice(&1u32.to_le_bytes());
        body.extend_from_slice(&[5u8; 32]);
        body.extend_from_slice(&1u32.to_le_bytes());
        body.extend_from_slice(&0u32.to_le_bytes());

        // Wrap it in the TSNZ envelope the way kura does and confirm the client
        // decodes the compressed and plain forms identically.
        let compressed = zstd::stream::encode_all(&body[..], 3).unwrap();
        let mut wire = Vec::new();
        wire.extend_from_slice(b"TSNZ");
        wire.push(1);
        wire.extend_from_slice(&(body.len() as u64).to_le_bytes());
        wire.extend_from_slice(&compressed);

        let from_zstd = Snapshot::decode(&wire).expect("compressed decodes");
        let from_plain = Snapshot::decode(&body).expect("plain decodes");
        assert_eq!(from_zstd.watermark, 555);
        assert_eq!(from_zstd.watermark, from_plain.watermark);
        assert_eq!(from_zstd.nodes.len(), from_plain.nodes.len());
        assert!(from_zstd.manifest(&[5u8; 32]).is_some());

        // A declared length that disagrees with the real body is a torn
        // payload: refuse rather than serve a half-decoded view.
        let mut wrong_len = wire.clone();
        wrong_len[5..13].copy_from_slice(&(body.len() as u64 + 1).to_le_bytes());
        assert!(Snapshot::decode(&wrong_len).is_none());

        // An absurd declared length must be rejected before allocating.
        let mut huge = wire.clone();
        huge[5..13].copy_from_slice(&(u64::MAX).to_le_bytes());
        assert!(Snapshot::decode(&huge).is_none());

        // Zip bomb: a stream that expands far past a small declared length must
        // be rejected — and the bounded decode stops one byte past `declared`
        // rather than expanding the whole stream. The stream here inflates to
        // 100 KiB while the envelope claims 8 bytes.
        let bomb_body = vec![0u8; 100 * 1024];
        let bomb_stream = zstd::stream::encode_all(&bomb_body[..], 3).unwrap();
        let mut bomb = Vec::new();
        bomb.extend_from_slice(b"TSNZ");
        bomb.push(1);
        bomb.extend_from_slice(&8u64.to_le_bytes());
        bomb.extend_from_slice(&bomb_stream);
        assert!(Snapshot::decode(&bomb).is_none());
    }

    #[test]
    fn materialization_sharing_releases_completed_working_batches() {
        let reads = SharedBlobReads::default();
        let first = reapi::Digest { hash: "first".into(), size_bytes: 3 << 20 };
        let later = reapi::Digest { hash: "later".into(), size_bytes: 30 << 20 };
        let (started, later_started) = std::sync::mpsc::channel();
        let (release, released) = std::sync::mpsc::channel();

        std::thread::scope(|scope| {
            let reads = &reads;
            let first = &first;
            let later = &later;
            let background = scope.spawn(move || {
                reads.read(1, &[first.clone(), later.clone()], |wanted| {
                    assert_eq!(wanted.len(), 1, "each working batch owns only its reads");
                    if wanted[0].hash == later.hash {
                        started.send(()).unwrap();
                        released.recv_timeout(Duration::from_secs(10)).unwrap();
                    }
                    Ok(HashMap::from([(wanted[0].hash.clone(), b"verified".to_vec())]))
                })
            });
            later_started.recv_timeout(Duration::from_secs(5)).unwrap();
            let (finished, result) = std::sync::mpsc::channel();
            let demand = scope.spawn(move || {
                finished.send(reads.read(1, std::slice::from_ref(first), |_| {
                    Ok(HashMap::from([(first.hash.clone(), b"verified".to_vec())]))
                })).unwrap();
            });
            let completed = result.recv_timeout(Duration::from_secs(3));
            release.send(()).unwrap();
            demand.join().unwrap();
            assert_eq!(background.join().unwrap().unwrap().len(), 2);
            assert_eq!(completed.expect("first output waited for later batch").unwrap()[&first.hash], b"verified");
        });
        assert!(reads.pending.lock().unwrap().is_empty());
    }

    fn wait_for_shared_reader(reads: &SharedBlobReads, remote: usize, hash: &str) {
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            let joined = reads
                .pending
                .lock()
                .unwrap()
                .get(&(remote, hash.to_string()))
                .is_some_and(|read| Arc::strong_count(read) >= 4);
            if joined {
                return;
            }
            assert!(
                Instant::now() < deadline,
                "follower did not join the in-flight read"
            );
            std::thread::yield_now();
        }
    }

    #[test]
    fn overlapping_materialization_reads_share_bytes_but_not_remote_instances() {
        let reads = Arc::new(SharedBlobReads::default());
        let a = reapi::blob_digest(b"a");
        let b = reapi::blob_digest(b"b");
        let c = reapi::blob_digest(b"c");
        let (started, owner_started) = std::sync::mpsc::channel();
        let (release, released) = std::sync::mpsc::channel();
        let owner = {
            let reads = reads.clone();
            let a = a.clone();
            let b = b.clone();
            std::thread::spawn(move || {
                reads.read(1, &[a.clone(), b.clone()], |wanted| {
                    assert_eq!(wanted.len(), 2);
                    started.send(()).unwrap();
                    released.recv().unwrap();
                    Ok(HashMap::from([
                        (a.hash.clone(), b"a".to_vec()),
                        (b.hash.clone(), b"b".to_vec()),
                    ]))
                })
            })
        };
        owner_started.recv_timeout(Duration::from_secs(5)).unwrap();
        let follower = {
            let reads = reads.clone();
            let b = b.clone();
            let c = c.clone();
            std::thread::spawn(move || {
                reads.read(1, &[b, c.clone()], |wanted| {
                    assert_eq!(wanted.len(), 1);
                    assert_eq!(
                        wanted[0].hash, c.hash,
                        "only the unclaimed blob goes on the wire"
                    );
                    Ok(HashMap::from([(c.hash.clone(), b"c".to_vec())]))
                })
            })
        };
        wait_for_shared_reader(&reads, 1, &b.hash);
        let other_remote = reads
            .read(2, &[b.clone()], |wanted| {
                assert_eq!(wanted.len(), 1);
                Ok(HashMap::from([(
                    b.hash.clone(),
                    b"separate remote".to_vec(),
                )]))
            })
            .unwrap();
        assert_eq!(other_remote[&b.hash], b"separate remote");
        release.send(()).unwrap();
        assert_eq!(owner.join().unwrap().unwrap()[&a.hash], b"a");
        let result = follower.join().unwrap().unwrap();
        assert_eq!(result[&b.hash], b"b");
        assert_eq!(result[&c.hash], b"c");
        assert!(reads.pending.lock().unwrap().is_empty());
    }

    #[test]
    fn failed_or_panicking_shared_reads_wake_followers_and_allow_retry() {
        for panic in [false, true] {
            let reads = Arc::new(SharedBlobReads::default());
            let digest = reapi::blob_digest(b"retry");
            let (started, owner_started) = std::sync::mpsc::channel();
            let (release, released) = std::sync::mpsc::channel();
            let owner = {
                let reads = reads.clone();
                let digest = digest.clone();
                std::thread::spawn(move || {
                    std::panic::catch_unwind(|| {
                        reads.read(1, &[digest], |_| {
                            started.send(()).unwrap();
                            released.recv().unwrap();
                            if panic {
                                panic!("injected fetch panic");
                            }
                            Err("injected transport error".into())
                        })
                    })
                })
            };
            owner_started.recv_timeout(Duration::from_secs(5)).unwrap();
            let (finished, result) = std::sync::mpsc::channel();
            let follower = {
                let reads = reads.clone();
                let digest = digest.clone();
                std::thread::spawn(move || {
                    finished
                        .send(reads.read(1, &[digest], |_| panic!("must join owner")))
                        .unwrap()
                })
            };
            wait_for_shared_reader(&reads, 1, &digest.hash);
            release.send(()).unwrap();
            assert!(result
                .recv_timeout(Duration::from_secs(5))
                .unwrap()
                .is_err());
            follower.join().unwrap();
            let owner_result = owner.join().unwrap();
            if panic {
                assert!(owner_result.is_err());
            } else {
                assert!(owner_result.unwrap().is_err());
            }
            assert!(reads.pending.lock().unwrap().is_empty());
            let retried = reads
                .read(1, &[digest.clone()], |_| {
                    Ok(HashMap::from([(digest.hash.clone(), b"retry".to_vec())]))
                })
                .unwrap();
            assert_eq!(retried[&digest.hash], b"retry");
        }
    }

    #[test]
    fn missing_shared_blobs_remain_missing_and_are_not_cached() {
        let reads = SharedBlobReads::default();
        let digest = reapi::blob_digest(b"later");
        assert!(reads
            .read(1, &[digest.clone()], |_| Ok(HashMap::new()))
            .unwrap()
            .is_empty());
        assert!(reads.pending.lock().unwrap().is_empty());
        assert_eq!(
            reads
                .read(1, &[digest.clone()], |_| Ok(HashMap::from([(
                    digest.hash.clone(),
                    b"later".to_vec()
                )])))
                .unwrap()[&digest.hash],
            b"later"
        );
    }

    #[test]
    fn demand_coalescer_routes_concurrent_fetches_correctly() {
        use std::sync::atomic::AtomicUsize;

        let coalescer = Arc::new(DemandCoalescer::new());
        // Sums digests.len() over every batch call: with each hash fetched at
        // most once, coalescing can only lower the CALL count, never change
        // this sum — so a total above the worker count would mean a hash was
        // fetched twice, and below it would mean one was dropped.
        let fetched_total = Arc::new(AtomicUsize::new(0));

        let digest = |n: u8| reapi::Digest {
            hash: reapi::hex(&[n; 32]),
            size_bytes: 3,
        };

        let mut handles = Vec::new();
        for n in 0..8u8 {
            let coalescer = coalescer.clone();
            let fetched_total = fetched_total.clone();
            handles.push(std::thread::spawn(move || {
                coalescer
                    .fetch(&digest(n), |digests| {
                        fetched_total.fetch_add(digests.len(), Ordering::SeqCst);
                        Ok(digests
                            .iter()
                            .map(|d| (d.hash.clone(), d.hash.clone().into_bytes()))
                            .collect())
                    })
                    .expect("fetch succeeds")
                    .expect("blob present")
            }));
        }
        for (n, handle) in handles.into_iter().enumerate() {
            let bytes = handle.join().unwrap();
            assert_eq!(
                bytes,
                digest(n as u8).hash.into_bytes(),
                "each worker gets its own blob"
            );
        }
        assert_eq!(
            fetched_total.load(Ordering::SeqCst),
            8,
            "every hash fetched exactly once across all batches"
        );
    }

    #[test]
    fn demand_coalescer_reports_missing_and_failure_per_waiter() {
        let coalescer = DemandCoalescer::new();
        let present = reapi::Digest {
            hash: reapi::hex(&[1; 32]),
            size_bytes: 3,
        };
        // A hash the batch read does not return is a miss (Ok(None)).
        let missing = coalescer
            .fetch(&present, |_| Ok(HashMap::new()))
            .expect("no transport error");
        assert!(missing.is_none(), "absent blob is a miss");

        // A present hash returns its bytes.
        let hit = coalescer
            .fetch(&present, |d| {
                Ok(d.iter().map(|d| (d.hash.clone(), vec![0xAB])).collect())
            })
            .expect("no transport error");
        assert_eq!(hit, Some(vec![0xAB]));

        // A transport error surfaces to the caller.
        let err = coalescer.fetch(&present, |_| Err("boom".to_string()));
        assert_eq!(err.unwrap_err(), "boom");
    }

    fn resolved_with(entries: Vec<(Vec<u8>, Resolution)>) -> Mutex<HashMap<Vec<u8>, Resolution>> {
        let mut map = HashMap::new();
        for (key, resolution) in entries {
            map.insert(key, resolution);
        }
        Mutex::new(map)
    }

    // The reported bug: a long-lived proxy caches an action-cache Hit, the user
    // wipes DerivedData, and the next resolve returns the stale Hit for a value
    // graph no longer on disk (compiler fails with `missing object`). The fix
    // makes the fast path verify presence: a Hit whose value object is gone must
    // NOT be served, and the path's stale in-memory state must be invalidated so
    // the re-resolve re-materializes the graph.
    #[test]
    fn cached_hit_with_wiped_value_reresolves_and_invalidates() {
        let key = b"action-key".to_vec();
        let value = b"value-digest".to_vec();
        let resolved = resolved_with(vec![(key.clone(), Resolution::Hit(value.clone()))]);

        let invalidated = Cell::new(false);
        let decision = fast_path(
            &resolved,
            &key,
            |probed| {
                assert_eq!(probed, value.as_slice());
                false // value object absent on disk (wiped)
            },
            || invalidated.set(true),
        );

        assert!(matches!(decision, FastPath::Resolve));
        assert!(
            invalidated.get(),
            "a Hit whose value object is missing must invalidate the path's stale caches"
        );
    }

    // The warm path must stay fast: a Hit whose value object is present is served
    // directly, without invalidation.
    #[test]
    fn cached_hit_present_is_served() {
        let key = b"action-key".to_vec();
        let value = b"value-digest".to_vec();
        let resolved = resolved_with(vec![(key.clone(), Resolution::Hit(value.clone()))]);

        let decision = fast_path(
            &resolved,
            &key,
            |_| true,
            || panic!("a present Hit must not invalidate"),
        );

        match decision {
            FastPath::Hit(served) => assert_eq!(served, value),
            _ => panic!("expected the present Hit to be served"),
        }
    }

    // A fresh negative is answered without a round trip and without probing disk.
    #[test]
    fn fresh_miss_is_served_without_probe() {
        let key = b"action-key".to_vec();
        let resolved = resolved_with(vec![(key.clone(), Resolution::Miss(Instant::now()))]);

        let decision = fast_path(
            &resolved,
            &key,
            |_| panic!("a Miss must not probe the value object"),
            || panic!("a Miss must not invalidate"),
        );

        assert!(matches!(decision, FastPath::Miss));
    }

    // A miss older than NEGATIVE_TTL falls through to a full resolve so a key
    // published later (by another machine) can still land.
    #[test]
    fn stale_miss_falls_through_to_resolve() {
        let key = b"action-key".to_vec();
        let stale = Instant::now() - NEGATIVE_TTL - Duration::from_secs(1);
        let resolved = resolved_with(vec![(key.clone(), Resolution::Miss(stale))]);

        let decision = fast_path(
            &resolved,
            &key,
            |_| panic!("a stale Miss must not probe the value object"),
            || panic!("a stale Miss must not invalidate"),
        );

        assert!(matches!(decision, FastPath::Resolve));
    }

    // No cache entry falls through to a full resolve.
    #[test]
    fn absent_key_falls_through_to_resolve() {
        let resolved = resolved_with(vec![]);

        let decision = fast_path(
            &resolved,
            b"unknown-key",
            |_| panic!("an absent key must not probe the value object"),
            || panic!("an absent key must not invalidate"),
        );

        assert!(matches!(decision, FastPath::Resolve));
    }

    // A present path idle less than IDLE_RECLAIM is kept.
    #[test]
    fn active_path_is_not_reclaimed() {
        assert!(!should_reclaim(Duration::from_secs(0), false));
        assert!(!should_reclaim(
            IDLE_RECLAIM - Duration::from_secs(1),
            false
        ));
    }

    // A present path idle past IDLE_RECLAIM is reclaimed.
    #[test]
    fn long_idle_path_is_reclaimed() {
        assert!(should_reclaim(IDLE_RECLAIM + Duration::from_secs(1), false));
    }

    // A path whose on-disk CAS is gone is reclaimed immediately, however recently
    // it was used (a deleted project/worktree never comes back).
    #[test]
    fn gone_cas_dir_is_reclaimed_regardless_of_idle() {
        assert!(should_reclaim(Duration::from_secs(0), true));
        assert!(should_reclaim(IDLE_RECLAIM + Duration::from_secs(1), true));
    }

    // A build that touched the CAS moments ago holds off a refresh, however
    // quiet the CPU looks: between two bursts of compiles the load average has
    // not caught up yet, and the build is exactly who we would be stealing from.
    #[test]
    fn recent_build_holds_off_a_refresh() {
        let reason = busy_verdict(Some(BUSY_AFTER_LAST_OP - Duration::from_secs(1)), Some(0.0));
        assert!(reason.is_some_and(|reason| reason.contains("build")));
    }

    // Once the build is long done and the machine is quiet, the refresh runs.
    #[test]
    fn quiet_machine_refreshes() {
        assert!(
            busy_verdict(Some(BUSY_AFTER_LAST_OP + Duration::from_secs(1)), Some(0.1)).is_none()
        );
        // A proxy that has served nothing yet has no last op to go on.
        assert!(busy_verdict(None, Some(0.1)).is_none());
    }

    // Something other than a build can keep the machine busy: it never touches
    // the CAS, so load is the only thing that sees it.
    #[test]
    fn loaded_machine_holds_off_a_refresh_with_no_build() {
        let reason = busy_verdict(
            Some(BUSY_AFTER_LAST_OP + Duration::from_secs(1)),
            Some(BUSY_LOAD_PER_CORE + 0.1),
        );
        assert!(reason.is_some_and(|reason| reason.contains("load")));
    }

    // A platform that will not report load must not wedge the refresh forever.
    #[test]
    fn unknown_load_does_not_hold_off_a_refresh() {
        assert!(busy_verdict(Some(BUSY_AFTER_LAST_OP + Duration::from_secs(1)), None).is_none());
    }

    fn generation(ino: u64, birth_nanos: u128) -> CasGeneration {
        CasGeneration { ino, birth_nanos, library: 0 }
    }

    // A recreated CAS directory (a wipe) is a change; a stable one, the first
    // observation, and a disappeared directory are not.
    #[test]
    fn generation_change_is_detected_only_on_recreate() {
        let g1 = generation(1, 100);
        let g2 = generation(2, 200);
        assert!(generation_changed(Some(g1), Some(g2)));
        assert!(generation_changed(Some(g2), Some(g1)));
        assert!(!generation_changed(Some(g1), Some(g1)));
        assert!(
            !generation_changed(None, Some(g1)),
            "first observation is not a change"
        );
        assert!(
            !generation_changed(Some(g1), None),
            "a gone dir is left to reclaim_idle"
        );
    }

    // A resolve's writes commit only if the generation it observed still holds;
    // a wipe/prune that advanced the counter mid-resolve drops them.
    #[test]
    fn writes_commit_only_on_the_observed_generation() {
        assert!(committable(7, 7));
        assert!(
            !committable(7, 8),
            "an advanced generation must drop stale writes"
        );
    }

    // Keylog lines round-trip: lowercase hex parses back to the raw key; blank
    // and malformed lines are dropped rather than corrupting the wavefront.

    // Deleting and recreating a directory at the same path yields a different
    // generation, which is the signal check_generation invalidates on. This is
    // the exact DerivedData-wipe reproduction, at the filesystem layer.
    #[test]
    fn recreated_directory_has_a_new_generation() {
        let dir = std::env::temp_dir().join(format!("cas-generation-{}", std::process::id()));
        let path = dir.to_string_lossy().into_owned();

        std::fs::create_dir_all(&dir).unwrap();
        let before = cas_generation(&path);

        std::fs::remove_dir_all(&dir).unwrap();
        std::fs::create_dir_all(&dir).unwrap();
        let after = cas_generation(&path);

        let _ = std::fs::remove_dir_all(&dir);

        assert!(before.is_some() && after.is_some());
        assert_ne!(
            before, after,
            "a recreated CAS directory must read as a new generation"
        );
    }

    // A Proxy with no remote: the wipe tests only drive `check_generation`,
    // which is local-only (restat, rebind, drop marks).
    #[test]
    fn the_endpoint_is_resolved_once_per_interval_not_once_per_request() {
        // Every first sight of an instance asks, and on a busy proxy that is
        // often. Resolution shells out to the CLI, so the interval is what
        // keeps it from becoming a process spawn per request.
        let proxy = test_proxy();
        let interval = Duration::from_secs(600);
        let start = 1_000_000_u64;

        assert!(proxy.claim_endpoint_resolution(start, interval));
        assert!(!proxy.claim_endpoint_resolution(start + 1, interval));
        assert!(!proxy.claim_endpoint_resolution(start + 599_999, interval));
        assert!(proxy.claim_endpoint_resolution(start + 600_000, interval));
    }

    #[test]
    fn a_proxy_without_an_endpoint_resolves_on_the_short_interval() {
        let proxy = Proxy::new(
            String::new(),
            crate::token::TokenProvider::from_env(),
            crate::upstream_path(),
            None,
            None,
        );

        assert_eq!(
            proxy.endpoint_resolution_interval(),
            ENDPOINT_ABSENT_INTERVAL
        );
        assert_eq!(
            test_proxy().endpoint_resolution_interval(),
            ENDPOINT_REFRESH_INTERVAL
        );
    }

    #[test]
    fn an_answer_the_cli_could_not_give_keeps_the_absent_interval() {
        let proxy = Proxy::new(
            String::new(),
            crate::token::TokenProvider::from_env(),
            crate::upstream_path(),
            None,
            None,
        );

        proxy.record_resolution(crate::endpoint::Resolution::Unknown, || true);

        assert_eq!(
            proxy.endpoint_resolution_interval(),
            ENDPOINT_ABSENT_INTERVAL
        );
    }

    #[test]
    fn a_proxy_without_an_endpoint_adopts_the_first_one_resolved() {
        let proxy = Proxy::new(
            String::new(),
            crate::token::TokenProvider::from_env(),
            crate::upstream_path(),
            None,
            None,
        );
        let resolved = crate::endpoint::ResolvedEndpoint {
            url: "http://127.0.0.1:2".to_string(),
            endpoints: None,
        };

        assert!(proxy.consider_endpoint(&resolved, || {
            proxy.current_endpoint_reachable("acme/app")
        }));
        assert_eq!(*proxy.grpc_url.read().unwrap(), "http://127.0.0.1:2");
        assert_eq!(
            proxy.endpoint_resolution_interval(),
            ENDPOINT_REFRESH_INTERVAL
        );
    }

    #[test]
    fn a_failing_resolution_is_retried_on_the_interval_not_on_every_request() {
        // The stamp is taken on the attempt, not on success. Stamping only on
        // success would spawn the CLI for every request while it is failing —
        // exactly when the machine is least able to afford it.
        let proxy = test_proxy();
        let interval = Duration::from_secs(600);

        assert!(proxy.claim_endpoint_resolution(1_000_000, interval));
        // No adoption follows; the next caller still has to wait its turn.
        assert!(!proxy.claim_endpoint_resolution(1_000_100, interval));
    }

    #[test]
    fn a_client_built_before_a_move_is_not_served_after_it() {
        // The interleaving two first-sight requests can produce: both miss,
        // the first resolves and adopts while the second is still building,
        // and the second then publishes its client after the clear has already
        // run. Nothing orders those two, so the published client has to be
        // recognised as belonging to the endpoint it was dialled at.
        let proxy = test_proxy();
        let before_move = proxy.remote_for("acme/app");
        let generation = proxy.endpoint_generation.load(Ordering::Acquire);

        assert!(proxy.adopt_endpoint("http://127.0.0.1:2".to_string()));

        // The slower request publishes what it built, after the clear.
        proxy
            .remotes
            .lock()
            .unwrap()
            .insert("acme/app".to_string(), (generation, before_move.clone()));

        let served = proxy.remote_for("acme/app");

        assert!(
            !Arc::ptr_eq(&before_move, &served),
            "a client stamped before the move must not be served after it"
        );
        assert_eq!(
            proxy.remotes.lock().unwrap().get("acme/app").unwrap().0,
            proxy.endpoint_generation.load(Ordering::Acquire),
            "the rebuilt client carries the endpoint now in force"
        );
    }

    #[test]
    fn adopting_a_moved_endpoint_drops_the_clients_bound_to_the_old_one() {
        // A client holds a channel opened against the address it was built
        // with. Leaving it in place would move the endpoint in name only, and
        // the proxy would go on talking to a region that is being torn down.
        let proxy = test_proxy();
        let _ = proxy.remote_for("acme/app");
        assert_eq!(proxy.remotes.lock().unwrap().len(), 1);

        assert!(proxy.adopt_endpoint("http://127.0.0.1:2".to_string()));

        assert_eq!(*proxy.grpc_url.read().unwrap(), "http://127.0.0.1:2");
        assert!(
            proxy.remotes.lock().unwrap().is_empty(),
            "clients bound to the old endpoint must not survive the move"
        );
    }

    #[test]
    fn re_resolving_to_the_same_endpoint_keeps_the_clients() {
        // The common case by far. Rebuilding every client each time the
        // endpoint is re-read would throw away warm connections on a schedule
        // for no reason.
        let proxy = test_proxy();
        let before = proxy.remote_for("acme/app");
        let current = proxy.grpc_url.read().unwrap().clone();

        assert!(!proxy.adopt_endpoint(current));

        let after = proxy.remote_for("acme/app");
        assert!(
            Arc::ptr_eq(&before, &after),
            "an unchanged endpoint must not rebuild the client"
        );
    }

    fn resolution(url: &str, endpoints: Option<&[&str]>) -> crate::endpoint::ResolvedEndpoint {
        crate::endpoint::ResolvedEndpoint {
            url: url.to_string(),
            endpoints: endpoints.map(|endpoints| {
                endpoints
                    .iter()
                    .map(|endpoint| endpoint.to_string())
                    .collect()
            }),
        }
    }

    #[test]
    fn a_single_disagreeing_resolution_does_not_move_off_a_serving_endpoint() {
        let proxy = test_proxy();
        let current = proxy.grpc_url.read().unwrap().clone();
        let before = proxy.remote_for("acme/app");
        let far = "http://127.0.0.1:2";

        assert!(!proxy.consider_endpoint(&resolution(far, Some(&[&current, far])), || true));

        assert_eq!(*proxy.grpc_url.read().unwrap(), current);
        assert!(Arc::ptr_eq(&before, &proxy.remote_for("acme/app")));
        assert_eq!(
            proxy.endpoint_resolution_interval(),
            ENDPOINT_CONFIRM_INTERVAL
        );
    }

    #[test]
    fn a_disagreement_repeated_by_the_next_resolution_moves() {
        let proxy = test_proxy();
        let current = proxy.grpc_url.read().unwrap().clone();
        let far = "http://127.0.0.1:2";

        assert!(!proxy.consider_endpoint(&resolution(far, Some(&[&current, far])), || true));
        assert!(proxy.consider_endpoint(&resolution(far, Some(&[&current, far])), || true));

        assert_eq!(*proxy.grpc_url.read().unwrap(), far);
        assert_eq!(
            proxy.endpoint_resolution_interval(),
            ENDPOINT_REFRESH_INTERVAL
        );
    }

    #[test]
    fn a_resolution_back_to_the_current_endpoint_discards_the_candidate() {
        let proxy = test_proxy();
        let current = proxy.grpc_url.read().unwrap().clone();
        let far = "http://127.0.0.1:2";
        let listed: &[&str] = &[&current, far];

        assert!(!proxy.consider_endpoint(&resolution(far, Some(listed)), || true));
        assert!(!proxy.consider_endpoint(&resolution(&current, Some(listed)), || true));
        assert!(!proxy.consider_endpoint(&resolution(far, Some(listed)), || true));

        assert_eq!(*proxy.grpc_url.read().unwrap(), current);
    }

    #[test]
    fn a_relocated_account_moves_on_the_first_resolution() {
        let proxy = test_proxy();
        let _ = proxy.remote_for("acme/app");
        let relocated = "http://127.0.0.1:2";

        assert!(
            proxy.consider_endpoint(&resolution(relocated, Some(&[relocated])), || {
                panic!("a relocation does not depend on the old endpoint still answering")
            })
        );

        assert_eq!(*proxy.grpc_url.read().unwrap(), relocated);
        assert!(proxy.remotes.lock().unwrap().is_empty());
    }

    #[test]
    fn an_unreachable_current_endpoint_is_left_on_the_first_resolution() {
        let proxy = test_proxy();
        let current = proxy.grpc_url.read().unwrap().clone();
        let far = "http://127.0.0.1:2";

        assert!(proxy.consider_endpoint(&resolution(far, Some(&[&current, far])), || false));

        assert_eq!(*proxy.grpc_url.read().unwrap(), far);
    }

    #[test]
    fn without_an_endpoint_list_a_disagreement_still_needs_confirming() {
        let proxy = test_proxy();
        let current = proxy.grpc_url.read().unwrap().clone();
        let far = "http://127.0.0.1:2";

        assert!(!proxy.consider_endpoint(&resolution(far, None), || true));
        assert_eq!(*proxy.grpc_url.read().unwrap(), current);
        assert!(proxy.consider_endpoint(&resolution(far, None), || true));
    }

    #[test]
    fn an_endpoint_refusing_connections_is_unreachable() {
        let proxy = test_proxy();

        assert!(!proxy.current_endpoint_reachable("acme/app"));
    }

    #[test]
    fn project_providers_coalesce_first_requests_and_survive_endpoint_moves() {
        let cli = crate::token::tests::FakeCli::new();
        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            cli.provider(),
            crate::upstream_path(),
            None,
            None,
        );
        proxy
            .endpoint_resolved_at_ms
            .store(crate::reapi::now_ms(), Ordering::Relaxed);
        let barrier = Arc::new(std::sync::Barrier::new(16));
        let threads: Vec<_> = (0..16)
            .map(|_| {
                let barrier = barrier.clone();
                std::thread::spawn(move || {
                    barrier.wait();
                    proxy
                        .remote_for("acme/one")
                        .refresh_token(Duration::from_secs(20));
                    proxy.tokens_for("acme/one")
                })
            })
            .collect();
        let provider = proxy.tokens_for("acme/one");
        for thread in threads {
            assert!(Arc::ptr_eq(&provider, &thread.join().unwrap()));
        }
        assert_eq!(
            std::fs::read_to_string(cli.0.join("calls")).unwrap(),
            "acme/one\n"
        );
        proxy.adopt_endpoint("http://127.0.0.1:2".into());
        assert!(Arc::ptr_eq(&provider, &proxy.tokens_for("acme/one")));
        proxy
            .remote_for("acme/one")
            .refresh_token(Duration::from_secs(20));
        proxy.maintain_token(Duration::from_secs(20));
        proxy
            .remote_for("acme/two")
            .refresh_token(Duration::from_secs(20));
        assert!(!Arc::ptr_eq(&provider, &proxy.tokens_for("acme/two")));
        assert_eq!(
            std::fs::read_to_string(cli.0.join("calls")).unwrap(),
            "acme/one\nacme/two\n"
        );
    }

    fn test_proxy() -> &'static Proxy {
        Proxy::new(
            "http://127.0.0.1:1".to_string(),
            crate::token::TokenProvider::from_env(),
            crate::upstream_path(),
            None,
            None,
        )
    }

    // Builds a PathState over a real on-disk CAS at `path`, the way `path_state`
    // does, so the wipe tests drive the production probe rather than a copy.
    fn path_state_for(path: &str) -> &'static PathState {
        path_state_with_open(
            path,
            Box::new(|up: &'static Upstream, path: &str| unsafe { open_cas(up, path) }),
        )
    }

    // The initial handle is always a real one; `open` serves every reopen.
    fn path_state_with_open(path: &str, open: OpenCas) -> &'static PathState {
        let up = Upstream::shared(&crate::upstream_path()).unwrap();
        let cas = unsafe { open_cas(up, path).unwrap() };
        Box::leak(Box::new(PathState::new(
            crate::upstream_path(),
            open,
            Some(OpenStore { up, cas }),
            path,
            0,
            Box::leak(Box::new(StoreStalls::new())),
        )))
    }

    // Stores a childless object and returns its digest.
    fn store_probe_object(state: &PathState, payload: &[u8]) -> Vec<u8> {
        store_probe_object_with_refs(state, payload, &[])
    }

    fn store_probe_object_with_refs(
        state: &PathState,
        payload: &[u8],
        refs: &[Vec<u8>],
    ) -> Vec<u8> {
        unsafe {
            let cas_guard = state.cas.read().unwrap();
            let OpenStore { up, cas } = cas_guard.expect("probe CAS must be open");
            let refs: Vec<_> = refs
                .iter()
                .map(|digest| {
                    let mut id = llcas_objectid_t { opaque: 0 };
                    let mut error = std::ptr::null_mut();
                    let failed = (up.llcas_cas_get_objectid)(
                        cas,
                        llcas_digest_t { data: digest.as_ptr(), size: digest.len() },
                        &mut id,
                        &mut error,
                    );
                    let detail = take_error(up, error);
                    assert!(!failed, "get_objectid must succeed: {detail:?}");
                    id
                })
                .collect();
            let data = llcas_data_t {
                data: payload.as_ptr() as *const std::ffi::c_void,
                size: payload.len(),
            };
            let mut id = llcas_objectid_t { opaque: 0 };
            let mut error: *mut std::ffi::c_char = std::ptr::null_mut();
            let failed = (up.llcas_cas_store_object)(
                cas,
                data,
                if refs.is_empty() { std::ptr::null() } else { refs.as_ptr() },
                refs.len(),
                &mut id,
                &mut error,
            );
            let detail = take_error(up, error);
            assert!(!failed, "store must succeed: {detail:?}");
            let digest = (up.llcas_objectid_get_digest)(cas, id);
            std::slice::from_raw_parts(digest.data, digest.size).to_vec()
        }
    }

    struct TempCasDir(std::path::PathBuf);

    // `Drop` never runs when a test run is killed, and each store can hold
    // gigabytes, so the first store of every run reclaims the stores of runs
    // whose process is gone.
    static SWEEP_DEAD_RUN_STORES: std::sync::Once = std::sync::Once::new();

    fn sweep_dead_run_stores(root: &std::path::Path) {
        let Ok(entries) = std::fs::read_dir(root) else {
            return;
        };
        for entry in entries.flatten() {
            let name = entry.file_name();
            let Some(name) = name.to_str() else { continue };
            if !name.starts_with("cas-") {
                continue;
            }
            let Some(pid) = name
                .rsplit('-')
                .next()
                .and_then(|pid| pid.parse::<libc::pid_t>().ok())
            else {
                continue;
            };
            if pid <= 0 || pid as u32 == std::process::id() {
                continue;
            }
            if !entry.file_type().map(|kind| kind.is_dir()).unwrap_or(false) {
                continue;
            }
            let dead = unsafe { libc::kill(pid, 0) } == -1
                && std::io::Error::last_os_error().raw_os_error() == Some(libc::ESRCH);
            if dead {
                let _ = std::fs::remove_dir_all(entry.path());
            }
        }
    }

    impl TempCasDir {
        fn new(tag: &str) -> Self {
            SWEEP_DEAD_RUN_STORES.call_once(|| sweep_dead_run_stores(&std::env::temp_dir()));
            let dir = std::env::temp_dir().join(format!("cas-{tag}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(&dir).unwrap();
            Self(dir)
        }
        fn path(&self) -> String {
            self.0.to_string_lossy().into_owned()
        }
        // The user action: `rm -rf DerivedData`, then the build recreates it.
        fn wipe(&self) {
            std::fs::remove_dir_all(&self.0).unwrap();
            std::fs::create_dir_all(&self.0).unwrap();
        }
    }

    impl Drop for TempCasDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn sweep_reclaims_only_stores_of_dead_runs() {
        if run_in_cas_subprocess() {
            return;
        }
        let root = TempCasDir::new("sweep-root");
        let mut child = std::process::Command::new("true").spawn().unwrap();
        let dead_pid = child.id();
        child.wait().unwrap();
        let live_pid = unsafe { libc::getppid() };
        let dead = root.0.join(format!("cas-x-{dead_pid}"));
        let live = root.0.join(format!("cas-x-{live_pid}"));
        let own = root.0.join(format!("cas-x-{}", std::process::id()));
        let unrelated = root.0.join(format!("other-x-{dead_pid}"));
        for dir in [&dead, &live, &own, &unrelated] {
            std::fs::create_dir_all(dir.join("v1")).unwrap();
        }

        sweep_dead_run_stores(&root.0);

        assert!(!dead.exists(), "a store of a dead run must be reclaimed");
        assert!(live.exists(), "a store of a live run must be kept");
        assert!(own.exists(), "this run's stores must be kept");
        assert!(
            unrelated.exists(),
            "directories that are not stores must be kept"
        );
    }

    // The regression this whole guard exists for. An llcas handle pins the store
    // it opened: after the directory is wiped, the pre-wipe handle still answers
    // from the deleted inodes, so `load_present` reports objects the compiler
    // cannot see. `is_local` trusts it, skips re-fetching, and clang -- which
    // FAILS rather than recompiles on a missing object -- breaks the build.
    // Rebinding the handle is what makes the probe authoritative again.
    #[test]
    fn load_present_does_not_answer_from_a_wiped_store() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("wipe-read");
        let state = path_state_for(&dir.path());
        let digest = store_probe_object(state, b"tuist-cas-wipe-probe");
        assert!(
            state.load_present(&digest),
            "sanity: the object is present before the wipe"
        );

        dir.wipe();
        state.reopen_cas().unwrap();

        assert!(
            !state.load_present(&digest),
            "a wiped store must read as empty: reporting the object present              skips the re-fetch and fails the compiler with `missing object`"
        );
    }

    // The write half: a store through a pre-wipe handle reports success but
    // lands in the deleted store, so re-fetching alone could never heal the
    // build. After rebinding, what the proxy writes is what the compiler reads.
    #[test]
    fn stores_after_a_wipe_land_in_the_live_store() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("wipe-write");
        let state = path_state_for(&dir.path());

        dir.wipe();
        state.reopen_cas().unwrap();

        let digest = store_probe_object(state, b"stored-after-the-wipe");
        // A handle opened fresh is what the compiler in its own process gets.
        let compiler_view = path_state_for(&dir.path());
        assert!(
            compiler_view.load_present(&digest),
            "an object stored after the wipe must be visible to a handle opened              independently: otherwise the proxy is writing into a deleted store"
        );
    }

    // The generation directories of a store, sorted. llcas names them `v1.N`;
    // the chain they form is the only thing a size limit acts on.
    fn generations(dir: &TempCasDir) -> Vec<String> {
        generations_at(&dir.0)
    }

    fn generations_at(store: &Path) -> Vec<String> {
        let mut found: Vec<String> = std::fs::read_dir(store)
            .unwrap()
            .flatten()
            .map(|entry| entry.file_name().to_string_lossy().into_owned())
            .filter(|name| name.starts_with("v1."))
            .collect();
        found.sort();
        found
    }

    // Writes until the store holds at least `bytes`. Callers overshoot the limit
    // they then prune against by a wide margin: llcas decides to rotate on its
    // OWN accounting of the live chain, which reports well under what the
    // directory occupies, so a store only a little past its limit does not
    // rotate.
    fn fill_to(state: &PathState, dir: &TempCasDir, bytes: u64) {
        let mut nonce = 0u64;
        while directory_size(&dir.path()) <= bytes {
            let mut payload = vec![0u8; 64 * 1024];
            payload[..8].copy_from_slice(&nonce.to_be_bytes());
            store_probe_object(state, &payload);
            nonce += 1;
            assert!(nonce < 100_000, "the store never grew past the target");
        }
    }

    /// The defect this path exists for: `COMPILATION_CACHE_LIMIT_SIZE` bounds a
    /// GENERATION, and nothing collects the generations that fall out of the
    /// chain, so the directory grows without bound (measured to 9.4x its limit
    /// and still climbing) while the store keeps reporting itself small.
    ///
    /// Two rounds, because that is what it takes to observe a collection: the
    /// first rotation only demotes the full primary to upstream, and it is the
    /// SECOND that pushes the original off the end for the prune to delete.
    #[test]
    fn a_prune_rotates_the_chain_and_collects_what_falls_off_it() {
        if run_in_cas_subprocess() {
            return;
        }
        const LIMIT: u64 = 16 * 1024 * 1024;
        const FILL: u64 = 24 * 1024 * 1024;
        let dir = TempCasDir::new("prune-rotate");
        let state = path_state_for(&dir.path());

        fill_to(state, &dir, FILL);
        let before = generations(&dir);
        assert_eq!(before.len(), 1, "a fresh store starts on one generation");

        state.prune_ondisk(LIMIT).unwrap();
        let rotated = generations(&dir);
        assert_eq!(
            rotated.len(),
            2,
            "an over-limit store must rotate: a new primary, the old one kept as \
             upstream. This is why the footprint settles at ~2x the configured \
             limit, and why the volume has to be budgeted for both."
        );
        assert!(
            rotated.contains(&before[0]),
            "the full generation is demoted, not deleted: it is the warm cache"
        );

        fill_to(state, &dir, directory_size(&dir.path()) + FILL);
        // Measured now, because a collected generation cannot be measured after.
        let doomed = directory_size(&dir.0.join(&before[0]).to_string_lossy());
        let reclaimed = state.prune_ondisk(LIMIT).unwrap();
        assert!(
            !generations(&dir).contains(&before[0]),
            "the generation that fell off the chain must be DELETED. Left in \
             place it is exactly the unbounded growth that fills the account's \
             cache volume every ~2 days"
        );
        // Exactly the collected generation, not the directory's net change. The
        // rotation opens a new primary whose own preallocation lands in the same
        // directory, so a net reading is offset by it -- measured on a real
        // store, a prune that deleted a whole generation reported 0 bytes freed.
        // This figure is what teardown logs and what the fleet is judged by, so
        // it has to mean what it says.
        assert_eq!(
            reclaimed, doomed,
            "reclaim must be the size of the generation collected"
        );
        assert!(
            reclaimed > 0,
            "a collection that frees no bytes is not a collection"
        );
    }

    /// Concurrent first requests for one path must produce ONE registered state,
    /// because every extra handle they open is never closed again — and an
    /// orphaned handle keeps the generation chain live, so the prune that is
    /// supposed to bound the store rotates nothing and reports success anyway.
    ///
    /// Reproduced before the fix with exactly this shape: 16 threads produced 16
    /// states, after which pruning a 24 MiB store against a 1 MiB limit returned
    /// `Ok(0)` with `v1.1` still in place.
    #[test]
    fn concurrent_registrations_leave_exactly_one_handle_on_the_store() {
        if run_in_cas_subprocess() {
            return;
        }
        const LIMIT: u64 = 1024 * 1024;
        let dir = TempCasDir::new("register-race");
        let proxy = test_proxy();
        let path = dir.path();
        let opens = Arc::new(AtomicU64::new(0));

        let states: Vec<&'static PathState> = std::thread::scope(|scope| {
            let handles: Vec<_> = (0..16)
                .map(|_| {
                    let path = path.clone();
                    let opens = opens.clone();
                    scope.spawn(move || {
                        proxy
                            .path_state_opening_with(&path, || {
                                Box::new(move |up: &'static Upstream, path: &str| {
                                    opens.fetch_add(1, Ordering::SeqCst);
                                    unsafe { open_cas(up, path) }
                                })
                            })
                            .expect("register")
                    })
                })
                .collect();
            handles.into_iter().map(|h| h.join().unwrap()).collect()
        });

        let first = states[0] as *const PathState;
        assert!(
            states.iter().all(|s| *s as *const PathState == first),
            "every racing registration must resolve to the same state: the \
             losers' handles are never closed, and one of them is enough to \
             keep the chain live forever"
        );
        assert!(wait_until_serving(proxy, states[0]), "the store opens");
        assert_eq!(opens.load(Ordering::SeqCst), 1, "and only one handle is opened");

        // The invariant that matters is not the pointer but what it implies: the
        // state's handle is the only one, so disposing it is the last close and
        // the rotation can happen.
        fill_to(states[0], &dir, 24 * 1024 * 1024);
        let before = generations(&dir);
        states[0].prune_ondisk(LIMIT).unwrap();
        assert_ne!(
            generations(&dir),
            before,
            "an over-limit store must still rotate after concurrent registration"
        );
    }

    /// A project's `storeSizeLimit` is enforced without a caller asking: a store
    /// within it is left alone, a store past it is brought back within it, and a
    /// store is measured at most once per STORE_BOUND_INTERVAL.
    #[test]
    fn a_store_past_its_projects_size_limit_is_pruned() {
        if run_in_cas_subprocess() {
            return;
        }
        const LIMIT: u64 = 4 * 1024 * 1024;
        let proxy = test_proxy();

        let within = TempCasDir::new("bound-within");
        let within_state = path_state_for(&within.path());
        fill_to(within_state, &within, 24 * 1024 * 1024);
        let untouched = generations(&within);
        assert!(
            proxy
                .bound_store(&within.path(), within_state, u64::MAX)
                .is_none(),
            "a store within its limit is left alone"
        );
        assert_eq!(generations(&within), untouched);

        let over = TempCasDir::new("bound-over");
        let over_state = path_state_for(&over.path());
        fill_to(over_state, &over, 24 * 1024 * 1024);
        proxy
            .bound_store(&over.path(), over_state, LIMIT)
            .expect("a store past its limit is pruned")
            .join()
            .unwrap();
        assert_eq!(generations(&over), vec!["v1.2"]);
        assert!(directory_size(&over.path()) <= LIMIT);

        fill_to(over_state, &over, 24 * 1024 * 1024);
        assert!(
            proxy.bound_store(&over.path(), over_state, LIMIT).is_none(),
            "a store measured within STORE_BOUND_INTERVAL is not measured again"
        );
        assert!(directory_size(&over.path()) > LIMIT);
    }

    #[test]
    fn a_prune_rotates_a_primary_past_half_its_limit_and_collects_what_falls_off() {
        const MIB: u64 = 1024 * 1024;
        let sizes = BTreeMap::from([(1, 3 * MIB), (2, 3 * MIB), (3, 3 * MIB)]);

        assert_eq!(
            plan_generations(&sizes, 4 * MIB, true),
            GenerationPlan { unreachable: vec![1], rotate_to: Some(4), demoted: vec![2] }
        );
        assert_eq!(
            plan_generations(&sizes, 6 * MIB, true),
            GenerationPlan { unreachable: vec![1], ..GenerationPlan::default() },
            "a primary within half the limit does not rotate, as llcas's would not"
        );
        assert_eq!(
            plan_generations(&sizes, 0, true),
            GenerationPlan { unreachable: vec![1], ..GenerationPlan::default() },
            "a prune with no limit to impose only collects what is unreachable"
        );
        assert_eq!(
            plan_generations(&sizes, 4 * MIB, false),
            GenerationPlan { unreachable: vec![1], ..GenerationPlan::default() },
            "a store something holds open is not ours to rotate"
        );
    }

    #[test]
    fn a_prune_collects_an_upstream_larger_than_the_stores_whole_allowance() {
        const MIB: u64 = 1024 * 1024;

        assert_eq!(
            plan_generations(&BTreeMap::from([(1, 20 * MIB)]), 4 * MIB, true),
            GenerationPlan { unreachable: vec![], rotate_to: Some(2), demoted: vec![1] }
        );
        assert_eq!(
            plan_generations(&BTreeMap::from([(1, 20 * MIB), (2, MIB)]), 4 * MIB, true),
            GenerationPlan { unreachable: vec![], rotate_to: None, demoted: vec![1] }
        );
        assert_eq!(
            plan_generations(&BTreeMap::from([(1, 8 * MIB), (2, MIB)]), 4 * MIB, true),
            GenerationPlan::default(),
            "an upstream within the allowance is the warm cache and stays"
        );
        assert_eq!(
            plan_generations(&BTreeMap::from([(1, 20 * MIB), (2, MIB)]), 4 * MIB, false),
            GenerationPlan::default(),
            "an upstream is live for whoever holds the store open"
        );
    }

    /// `v9.*` is the compilers' own layout, which no upstream plugin reads.
    #[test]
    fn a_prune_bounds_a_store_in_a_layout_the_upstream_plugin_does_not_read() {
        if run_in_cas_subprocess() {
            return;
        }
        const MIB: usize = 1024 * 1024;
        let dir = TempCasDir::new("prune-foreign-layout");
        std::fs::write(dir.0.join("lock"), b"").unwrap();
        write_generation(&dir.0, 1, "v9.data", 3 * MIB);
        write_generation(&dir.0, 2, "v9.data", 3 * MIB);
        let upstream = directory_size(&dir.0.join("v1.1").to_string_lossy());

        let pruned = prune_store(&dir.path(), 4 * MIB as u64).unwrap();

        assert_eq!(pruned, StorePrune { reclaimed: upstream, held_open: false });
        assert_eq!(generations(&dir), vec!["v1.2", "v1.3"]);
        assert_eq!(entries_of(&dir.0.join("v1.2")), vec!["v9.data"]);
        assert!(entries_of(&dir.0.join("v1.3")).is_empty());
    }

    #[test]
    fn a_prune_of_a_store_held_open_collects_only_what_is_unreachable() {
        if run_in_cas_subprocess() {
            return;
        }
        const MIB: usize = 1024 * 1024;
        let dir = TempCasDir::new("prune-held-lock");
        write_generation(&dir.0, 1, "v9.data", MIB);
        write_generation(&dir.0, 2, "v9.data", 3 * MIB);
        write_generation(&dir.0, 3, "v9.data", 3 * MIB);
        let handle = std::fs::File::create(dir.0.join("lock")).unwrap();
        handle.try_lock_shared().unwrap();
        let unreachable = directory_size(&dir.0.join("v1.1").to_string_lossy());

        let pruned = prune_store(&dir.path(), 1).unwrap();

        assert_eq!(pruned, StorePrune { reclaimed: unreachable, held_open: true });
        assert_eq!(generations(&dir), vec!["v1.2", "v1.3"]);
    }

    #[test]
    fn a_store_rotated_on_disk_is_the_chain_the_upstream_plugin_expects() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("prune-upstream-roundtrip");
        let digests = store_directly(&dir.path(), payloads(1, 1));

        let limit = directory_size(&dir.0.join("v1.1").to_string_lossy());
        prune_store(&dir.path(), limit).unwrap();
        assert_eq!(generations(&dir), vec!["v1.1", "v1.2"]);
        assert!(path_state_for(&dir.path()).load_present(&digests[0]));
    }

    #[test]
    fn a_prune_runs_on_a_full_volume_and_frees_it() {
        if run_in_cas_subprocess() {
            return;
        }
        const MIB: usize = 1024 * 1024;
        let Some(volume) = TestVolume::attach("prune-full") else { return };
        let store = volume.mount.join("builtin");
        std::fs::create_dir_all(&store).unwrap();
        std::fs::write(store.join("lock"), b"").unwrap();
        write_generation(&store, 1, "v9.data", 8 * MIB);
        write_generation(&store, 2, "v9.data", 8 * MIB);
        let upstream = directory_size(&store.join("v1.1").to_string_lossy());
        volume.fill();

        let pruned = prune_store(&store.to_string_lossy(), 4 * MIB as u64).unwrap();

        assert_eq!(pruned, StorePrune { reclaimed: upstream, held_open: false });
        assert_eq!(generations_at(&store), vec!["v1.2", "v1.3"]);
        assert!(volume.has_room());
    }

    #[test]
    fn a_proxy_prune_of_a_store_it_holds_runs_on_a_full_volume() {
        if run_in_cas_subprocess() {
            return;
        }
        const LIMIT: u64 = 8 * 1024 * 1024;
        let Some(volume) = TestVolume::attach("proxy-prune-full") else { return };
        let store = volume.mount.join("plugin");
        std::fs::create_dir_all(&store).unwrap();
        let path = store.to_string_lossy().into_owned();
        store_directly(&path, payloads(1, 128));
        prune_store(&path, LIMIT).unwrap();
        let kept = store_directly(&path, payloads(2, 128));
        let upstream = directory_size(&store.join("v1.1").to_string_lossy());
        let state = path_state_for(&path);
        volume.fill();

        let reclaimed = state.prune_ondisk(LIMIT).unwrap();

        assert_eq!(reclaimed, upstream);
        assert_eq!(generations_at(&store), vec!["v1.2", "v1.3"]);
        assert!(state.load_present(&kept[0]));
    }

    // Native CAS probes need genuine upstream digests, even for absent objects.
    // One-byte placeholders made a tiny closure test fault gigabytes of mappings.
    // Seed a separate store so these objects are still absent from the test's CAS.
    fn digests_for<const N: usize>(payloads: [&[u8]; N]) -> [Vec<u8>; N] {
        let seed = TempCasDir::new("digest-seed");
        store_directly(&seed.path(), payloads.into_iter().map(<[u8]>::to_vec).collect())
            .try_into()
            .unwrap()
    }

    /// Stores each payload through a handle of its own, disposed afterwards.
    fn store_directly(path: &str, payloads: Vec<Vec<u8>>) -> Vec<Vec<u8>> {
        let up = Upstream::shared(&crate::upstream_path()).unwrap();
        unsafe {
            let cas = open_cas(up, path).unwrap();
            let digests = payloads
                .iter()
                .map(|payload| {
                    let mut id = llcas_objectid_t { opaque: 0 };
                    let mut error: *mut std::ffi::c_char = std::ptr::null_mut();
                    let data = llcas_data_t { data: payload.as_ptr().cast(), size: payload.len() };
                    let failed =
                        (up.llcas_cas_store_object)(cas, data, std::ptr::null(), 0, &mut id, &mut error);
                    assert!(!failed, "store_object: {:?}", take_error(up, error));
                    let digest = (up.llcas_objectid_get_digest)(cas, id);
                    std::slice::from_raw_parts(digest.data, digest.size).to_vec()
                })
                .collect();
            (up.llcas_cas_dispose)(cas);
            digests
        }
    }

    fn payloads(seed: u8, count: u64) -> Vec<Vec<u8>> {
        (0..count)
            .map(|nonce| {
                let mut payload = vec![seed; 64 * 1024];
                payload[..8].copy_from_slice(&nonce.to_be_bytes());
                payload
            })
            .collect()
    }

    /// A small APFS disk image, attached for a test and detached when dropped.
    struct TestVolume {
        root: std::path::PathBuf,
        mount: std::path::PathBuf,
    }

    impl TestVolume {
        /// `None`, and the test skips, where no disk image can be attached.
        fn attach(tag: &str) -> Option<Self> {
            let root = std::env::temp_dir().join(format!("cas-volume-{tag}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&root);
            std::fs::create_dir_all(&root).unwrap();
            let volume = Self { mount: root.join("mount"), root };
            let image = volume.root.join("volume.dmg");
            let hdiutil = |arguments: &[&std::ffi::OsStr]| {
                std::process::Command::new("hdiutil")
                    .args(arguments)
                    .status()
                    .is_ok_and(|status| status.success())
            };
            let attached = hdiutil(&[
                "create".as_ref(), "-quiet".as_ref(), "-size".as_ref(), "64m".as_ref(),
                "-fs".as_ref(), "APFS".as_ref(), "-type".as_ref(), "UDIF".as_ref(),
                image.as_os_str(),
            ]) && hdiutil(&[
                "attach".as_ref(), "-quiet".as_ref(), "-nobrowse".as_ref(),
                "-mountpoint".as_ref(), volume.mount.as_os_str(), image.as_os_str(),
            ]);
            if !attached {
                eprintln!("skipping: could not create and attach an APFS disk image");
                return None;
            }
            Some(volume)
        }

        fn fill(&self) {
            use std::io::Write;
            let mut filler = std::fs::File::create(self.mount.join("filler")).unwrap();
            for piece in [1024 * 1024, 64 * 1024, 4096] {
                while filler.write_all(&vec![0x5Au8; piece]).is_ok() {}
            }
            assert!(!self.has_room(), "the volume must be full");
        }

        fn has_room(&self) -> bool {
            let probe = self.mount.join("probe");
            let written = std::fs::write(&probe, vec![0u8; 1024 * 1024]).is_ok();
            let _ = std::fs::remove_file(probe);
            written
        }
    }

    impl Drop for TestVolume {
        fn drop(&mut self) {
            let _ = std::process::Command::new("hdiutil")
                .args(["detach", "-quiet", "-force"])
                .arg(&self.mount)
                .status();
            let _ = std::fs::remove_dir_all(&self.root);
        }
    }

    fn write_generation(store: &Path, index: u64, file: &str, bytes: usize) {
        let generation = store.join(format!("v1.{index}"));
        std::fs::create_dir_all(&generation).unwrap();
        std::fs::write(generation.join(file), vec![0xA5u8; bytes]).unwrap();
    }

    fn entries_of(path: &Path) -> Vec<String> {
        let mut names: Vec<String> = std::fs::read_dir(path)
            .unwrap()
            .flatten()
            .map(|entry| entry.file_name().to_string_lossy().into_owned())
            .collect();
        names.sort();
        names
    }

    /// The halving is the contract, not arithmetic: a project configures what the
    /// store may OCCUPY. Cycles rather than one prune, because the footprint has
    /// to stay within the limit while the store keeps being written to, which is
    /// what a machine with no reserve for a store to overshoot into depends on.
    #[test]
    fn a_projects_store_size_limit_bounds_the_footprint_while_it_is_written_to() {
        if run_in_cas_subprocess() {
            return;
        }
        const LIMIT: u64 = 8 * 1024 * 1024;
        let dir = TempCasDir::new("bound-footprint");
        let state = path_state_for(&dir.path());

        for cycle in 0..4 {
            fill_to(state, &dir, directory_size(&dir.path()) + LIMIT / 2);
            state.prune_ondisk(generation_limit(LIMIT)).unwrap();
            let occupied = directory_size(&dir.path());
            assert!(
                occupied <= LIMIT,
                "cycle {cycle}: the store occupies {occupied} bytes, past the \
                 {LIMIT}-byte limit its project set"
            );
        }
    }

    #[test]
    fn a_store_size_limit_is_a_footprint_split_across_two_generations() {
        assert_eq!(generation_limit(20 * 1024 * 1024 * 1024), 10 * 1024 * 1024 * 1024);
        assert_eq!(
            generation_limit(1),
            1,
            "a limit of 0 would lift the bound instead of imposing one"
        );
    }

    /// A prune deletes objects, so it waits for the store's spooled publications
    /// the way the runner's teardown drains before it prunes.
    #[test]
    fn a_store_with_spooled_publications_is_not_pruned_until_they_drain() {
        if run_in_cas_subprocess() {
            return;
        }
        const LIMIT: u64 = 4 * 1024 * 1024;
        let dir = TempCasDir::new("bound-spooled");
        let state = path_state_for(&dir.path());
        fill_to(state, &dir, 24 * 1024 * 1024);
        let before = generations(&dir);
        let spool = spool_dir(&dir.path());
        std::fs::create_dir_all(&spool).expect("spool");
        let record = spool.join("1234-0");
        std::fs::write(&record, b"record").expect("record");
        let proxy = test_proxy();

        assert!(
            proxy.bound_store(&dir.path(), state, LIMIT).is_none(),
            "a store that still owes publications is not pruned"
        );
        assert_eq!(generations(&dir), before);

        std::fs::remove_file(&record).expect("drain");
        proxy
            .bound_store(&dir.path(), state, LIMIT)
            .expect("once the spool drains, the next pass prunes the store")
            .join()
            .unwrap();
        assert_ne!(generations(&dir), before);
    }

    /// Its bulk sits in an upstream within the allowance, under a near-empty
    /// primary, so a prune would collect nothing and still take the path out of
    /// service.
    #[test]
    fn a_store_past_its_limit_that_a_prune_would_not_change_is_left_alone() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("bound-upstream-heavy");
        store_directly(&dir.path(), payloads(1, 256));
        prune_store(&dir.path(), directory_size(&dir.0.join("v1.1").to_string_lossy())).unwrap();
        let rotated = generations(&dir);
        let state = path_state_for(&dir.path());
        // An empty primary can occupy zero blocks, so total - 1 would put the
        // upstream itself over budget. Include allocated non-generation metadata
        // to exercise a store whose excess cannot be reclaimed by pruning.
        std::fs::write(dir.0.join("fixture-metadata"), [0u8; 4096]).unwrap();
        let probe = store_probe_object(state, b"small-active-primary");
        let counter = state.gen_counter.load(Ordering::SeqCst);
        let proxy = test_proxy();

        let limit = directory_size(&dir.path()) - 1;
        assert!(directory_size(&dir.path()) > limit);
        assert_eq!(spool_records(&dir.path()), 0);
        assert!(proxy.store_bound_checked.lock().unwrap().is_empty());
        let sizes = indexed_generation_sizes(&generation_sizes(&dir.path()));
        assert_eq!(
            plan_generations(&sizes, generation_limit(limit), true),
            GenerationPlan::default(),
            "fixture must have a small primary and an upstream within its allowance: {sizes:?}"
        );
        assert!(proxy.bound_store(&dir.path(), state, limit).is_none());
        assert!(proxy
            .store_bound_checked
            .lock()
            .unwrap()
            .contains_key(&dir.path()));
        assert_eq!(state.gen_counter.load(Ordering::SeqCst), counter);
        assert_eq!(generations(&dir), rotated);
        assert!(state.load_present(&probe));
    }

    // An automatic prune runs beside builds that start once the machine looks
    // idle. A dispose, open, or prune that does not return must not hold their
    // resolves, which answer misses meanwhile, nor the maintenance loop.
    #[test]
    fn a_blocked_automatic_prune_parks_neither_resolves_nor_the_maintenance_loop() {
        if run_in_cas_subprocess() {
            return;
        }
        const LIMIT: u64 = 2 * 1024 * 1024;
        const QUEUED: usize = 8;
        let dir = TempCasDir::new("bound-blocked");
        let (entered_tx, entered_rx) = std::sync::mpsc::channel::<()>();
        let (release_tx, release_rx) = std::sync::mpsc::channel::<()>();
        let release_rx = Mutex::new(release_rx);
        let blocked = std::sync::atomic::AtomicBool::new(false);
        let state = path_state_with_open(
            &dir.path(),
            Box::new(move |up: &'static Upstream, path: &str| {
                if !blocked.swap(true, Ordering::SeqCst) {
                    let _ = entered_tx.send(());
                    let _ = release_rx.lock().unwrap().recv();
                }
                unsafe { open_cas(up, path) }
            }),
        );
        fill_to(state, &dir, 24 * 1024 * 1024);
        let digest = store_probe_object(state, b"served-before-the-blocked-prune");
        let key = b"bound-blocked-key".to_vec();
        state
            .resolved
            .lock()
            .unwrap()
            .insert(key.clone(), Resolution::Hit(digest));
        let proxy = test_proxy();
        let remote = proxy.remote_for("tuist/bound-blocked");

        let (returned_tx, returned_rx) = std::sync::mpsc::channel();
        let cas_path = dir.path();
        std::thread::spawn(move || {
            let _ = returned_tx.send(proxy.bound_store(&cas_path, state, LIMIT));
        });
        entered_rx
            .recv_timeout(Duration::from_secs(10))
            .expect("the prune must reach its reopen");
        let returned = returned_rx.recv_timeout(Duration::from_secs(5));

        let (answered_tx, answered_rx) = std::sync::mpsc::channel();
        for _ in 0..QUEUED {
            let remote = remote.clone();
            let key = key.clone();
            let answered = answered_tx.clone();
            std::thread::spawn(move || {
                let _ = answered.send(proxy.resolve(&remote, "tuist/bound-blocked", state, &key, None));
            });
        }
        drop(answered_tx);
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut answers = Vec::new();
        while answers.len() < QUEUED {
            let Some(left) = deadline.checked_duration_since(Instant::now()) else {
                break;
            };
            let Ok(answer) = answered_rx.recv_timeout(left) else {
                break;
            };
            answers.push(answer);
        }
        let _ = release_tx.send(());

        let prune = returned.expect("the maintenance loop must not wait for a blocked prune");
        assert_eq!(
            answers.len(),
            QUEUED,
            "every resolve must answer while the prune is blocked, not wait for it"
        );
        assert!(
            answers.iter().all(|answer| matches!(answer, Ok(None))),
            "a store being pruned answers misses: {answers:?}"
        );
        prune
            .expect("a store past its limit is pruned")
            .join()
            .unwrap();
        assert!(
            wait_until_serving(proxy, state),
            "the path serves again once the prune returns"
        );
        assert_eq!(generations(&dir), vec!["v1.2"]);
    }

    #[test]
    fn a_shared_store_is_bounded_by_the_smallest_limit_its_projects_set() {
        assert_eq!(shared_store_limit([None, Some(20), Some(10)]), Some(10));
        assert_eq!(
            shared_store_limit([None, None]),
            None,
            "a store no project bounded is unbounded"
        );
    }

    /// Xcode's default store is shared by every project on the machine. Taking
    /// the limit of whichever project declared the path last let a project
    /// without a limit switch another project's bound off, and a restart forgot
    /// every project but the last.
    #[test]
    fn a_project_without_a_limit_does_not_lift_another_projects_limit_on_a_shared_store() {
        let dir = std::env::temp_dir().join(format!("tuist-shared-limit-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).expect("temp dir");
        let registry = dir.join("registry");
        std::fs::write(
            sources_path_for(&registry),
            r#"{"tuist/bounded":{"storeSizeLimit":1073741824},"tuist/unbounded":{}}"#,
        )
        .expect("write sources");
        let proxy_for = |registry: &Path| {
            Proxy::new(
                "http://127.0.0.1:1".into(),
                crate::token::TokenProvider::from_env(),
                String::new(),
                Some(registry.to_path_buf()),
                None,
            )
        };

        let proxy = proxy_for(&registry);
        proxy.resolve_instance("/shared", "tuist/bounded");
        proxy.resolve_instance("/shared", "tuist/unbounded");
        assert_eq!(proxy.store_size_limit("/shared"), Some(1024 * 1024 * 1024));

        let (routing, known) = load_registry(&registry);
        assert_eq!(
            routing.get("/shared").map(String::as_str),
            Some("tuist/unbounded"),
            "⌘B builds route to the project that declared the path last, which is also \
             what a proxy that reads only the last line sees"
        );
        assert_eq!(known.get("/shared").map(BTreeSet::len), Some(2));

        let restarted = proxy_for(&registry);
        assert_eq!(
            restarted.store_size_limit("/shared"),
            Some(1024 * 1024 * 1024),
            "a restart remembers every project that used the path"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    /// A CI machine that starts the proxy for each job and stops it after is
    /// never idle while the proxy runs, so only a pass at startup bounds it.
    #[test]
    fn a_registered_store_past_its_limit_is_pruned_as_the_proxy_starts() {
        const LIMIT: usize = 4 * 1024 * 1024;
        let dir = TempCasDir::new("bound-at-start");
        let registry = dir.0.join("registry");
        let bounded = store_in(&dir, "bounded");
        let unbounded = store_in(&dir, "unbounded");
        let spooled = store_in(&dir, "spooled");
        for store in [&bounded, &unbounded, &spooled] {
            write_generation(Path::new(store), 1, "v8.data", LIMIT + 1024 * 1024);
        }
        std::fs::create_dir_all(spool_dir(&spooled)).unwrap();
        std::fs::write(spool_dir(&spooled).join("1234-0"), b"record").unwrap();
        std::fs::write(
            &registry,
            format!("{bounded}\ttuist/bounded\n{unbounded}\ttuist/unbounded\n{spooled}\ttuist/bounded\n"),
        )
        .unwrap();
        std::fs::write(
            sources_path_for(&registry),
            format!(r#"{{"tuist/bounded":{{"storeSizeLimit":{LIMIT}}},"tuist/unbounded":{{}}}}"#),
        )
        .unwrap();

        registry_proxy(&registry).bound_registered_stores();

        assert_eq!(generations_at(Path::new(&bounded)), vec!["v1.2"]);
        assert_eq!(generations_at(Path::new(&unbounded)), vec!["v1.1"], "no project bounded it");
        assert_eq!(generations_at(Path::new(&spooled)), vec!["v1.1"], "it still owes publications");
    }

    fn registry_proxy(registry: &Path) -> &'static Proxy {
        Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            String::new(),
            Some(registry.to_path_buf()),
            None,
        )
    }

    fn store_in(dir: &TempCasDir, name: &str) -> String {
        let store = dir.0.join(name);
        std::fs::create_dir_all(&store).unwrap();
        store.to_string_lossy().into_owned()
    }

    fn a_day_past_the_forget_window() -> u64 {
        unix_seconds() - REGISTRY_FORGET_AFTER.as_secs() - 24 * 60 * 60
    }

    fn a_day_inside_the_forget_window() -> u64 {
        unix_seconds() - REGISTRY_FORGET_AFTER.as_secs() + 24 * 60 * 60
    }

    #[test]
    fn a_path_is_forgotten_when_its_store_is_gone_or_unused_past_the_window() {
        assert!(!should_forget(Duration::ZERO, false));
        assert!(!should_forget(REGISTRY_FORGET_AFTER, false));
        assert!(should_forget(REGISTRY_FORGET_AFTER + Duration::from_secs(1), false));
        assert!(should_forget(Duration::ZERO, true));
    }

    #[test]
    fn a_use_is_written_once_it_has_moved_past_the_record_interval() {
        let recorded = unix_seconds() - 24 * 60 * 60;
        let at = |seconds: u64| PathUse {
            at: recorded + seconds,
            recorded,
            revision: 0,
        };
        assert!(!at(0).needs_recording());
        assert!(!at(PATH_USE_RECORD_INTERVAL.as_secs() - 1).needs_recording());
        assert!(at(PATH_USE_RECORD_INTERVAL.as_secs()).needs_recording());
        assert!(PathUse {
            at: recorded,
            recorded: 0,
            revision: 0,
        }
        .needs_recording());
    }

    #[test]
    fn a_path_no_build_has_used_within_the_window_is_forgotten_and_a_used_one_is_kept() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("registry-unused");
        let registry = dir.0.join("registry");
        let idle = store_in(&dir, "idle");
        let used = store_in(&dir, "used");
        std::fs::write(&registry, format!("{idle}\ttuist/app\n{used}\ttuist/app\n")).unwrap();
        std::fs::write(
            uses_path_for(&registry),
            format!(
                "{idle}\t{}\n{used}\t{}\n",
                a_day_past_the_forget_window(),
                a_day_inside_the_forget_window()
            ),
        )
        .unwrap();

        registry_proxy(&registry).forget_unused_paths();

        let (routing, _) = load_registry(&registry);
        assert!(!routing.contains_key(&idle));
        assert_eq!(routing.get(&used).map(String::as_str), Some("tuist/app"));
        let uses = load_path_uses(&uses_path_for(&registry));
        assert!(!uses.contains_key(&idle));
        assert!(uses.contains_key(&used));
        assert_eq!(
            registry_proxy(&registry).resolve_instance(&idle, ""),
            None,
            "a restarted proxy has forgotten it too"
        );
        let staged = std::fs::read_dir(&dir.0)
            .unwrap()
            .flatten()
            .filter(|entry| entry.file_name().to_string_lossy().ends_with(".staged"))
            .count();
        assert_eq!(staged, 0);
    }

    #[test]
    fn a_path_whose_store_directory_is_gone_is_forgotten_however_recently_it_was_used() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("registry-gone");
        let registry = dir.0.join("registry");
        let deleted = dir.0.join("deleted").to_string_lossy().into_owned();
        std::fs::write(&registry, format!("{deleted}\ttuist/app\n")).unwrap();
        let proxy = registry_proxy(&registry);
        proxy.resolve_instance(&deleted, "tuist/app");

        proxy.forget_unused_paths();

        assert_eq!(proxy.resolve_instance(&deleted, ""), None);
        assert!(load_registry(&registry).0.is_empty());
    }

    /// A registry written before uses were recorded has none for any path.
    #[test]
    fn a_path_with_no_recorded_use_starts_its_clock_instead_of_being_forgotten() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("registry-unrecorded");
        let registry = dir.0.join("registry");
        let store = store_in(&dir, "store");
        std::fs::write(&registry, format!("{store}\ttuist/app\n")).unwrap();

        registry_proxy(&registry).forget_unused_paths();

        assert_eq!(
            load_registry(&registry).0.get(&store).map(String::as_str),
            Some("tuist/app")
        );
        let recorded = load_path_uses(&uses_path_for(&registry))
            .get(&store)
            .map(|path_use| path_use.at)
            .expect("the use is recorded");
        assert!(unix_seconds() - recorded < 60);
    }

    #[test]
    fn a_forgotten_path_is_registered_again_by_the_next_build_that_declares_its_instance() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("registry-reregister");
        let registry = dir.0.join("registry");
        let store = store_in(&dir, "store");
        std::fs::write(&registry, format!("{store}\ttuist/app\n")).unwrap();
        let unused = format!("{store}\t{}\n", a_day_past_the_forget_window());
        std::fs::write(uses_path_for(&registry), unused).unwrap();
        let proxy = registry_proxy(&registry);
        proxy.forget_unused_paths();
        assert_eq!(proxy.resolve_instance(&store, ""), None);

        proxy.resolve_instance(&store, "tuist/app");

        assert_eq!(proxy.resolve_instance(&store, "").as_deref(), Some("tuist/app"));
        proxy.forget_unused_paths();
        let restarted = registry_proxy(&registry);
        restarted.forget_unused_paths();
        assert_eq!(
            restarted.resolve_instance(&store, "").as_deref(),
            Some("tuist/app"),
            "an Xcode build that declares no instance routes after a restart"
        );
    }

    /// A client on the socket names the instance, and a registry line names one
    /// for later builds. A value that is not an `account/project` handle is
    /// neither routed nor saved, so it never becomes a `tuist` argument.
    #[test]
    fn an_instance_that_is_not_a_full_handle_is_neither_routed_nor_saved() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("registry-malformed-instance");
        let registry = dir.0.join("registry");
        let saved = store_in(&dir, "saved");
        let store = store_in(&dir, "store");
        std::fs::write(&registry, format!("{saved}\t--url=http://127.0.0.1:9/x\n")).unwrap();
        let proxy = registry_proxy(&registry);
        assert_eq!(proxy.resolve_instance(&saved, ""), None);

        let (mut client, server) = UnixStream::pair().unwrap();
        proxy
            .dispatch(
                Request {
                    version: crate::proxy_proto::PROTOCOL_VERSION,
                    op: OP_RESOLVE,
                    cas_path: store.clone(),
                    instance: "--url=http://127.0.0.1:9/x".into(),
                    payload: b"key".to_vec(),
                },
                server,
            )
            .unwrap();

        let (status, _) = crate::proxy_proto::read_response(&mut client).unwrap();
        assert_eq!(status, STATUS_MISS);
        assert!(proxy.remotes.lock().unwrap().is_empty());
        assert_eq!(proxy.resolve_instance(&store, ""), None);
        assert_eq!(
            std::fs::read_to_string(&registry).unwrap(),
            format!("{saved}\t--url=http://127.0.0.1:9/x\n")
        );
    }

    /// The build system's Clang lane declares no instance and routes through the
    /// registry, so its requests alone have to keep a path registered.
    #[test]
    fn a_build_that_routes_through_the_registry_keeps_its_path() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("registry-routed-use");
        let registry = dir.0.join("registry");
        let store = store_in(&dir, "store");
        std::fs::write(&registry, format!("{store}\ttuist/app\n")).unwrap();
        let unused = format!("{store}\t{}\n", a_day_past_the_forget_window());
        std::fs::write(uses_path_for(&registry), unused).unwrap();
        let proxy = registry_proxy(&registry);

        proxy.resolve_instance(&store, "");
        proxy.forget_unused_paths();

        assert_eq!(proxy.resolve_instance(&store, "").as_deref(), Some("tuist/app"));
        let recorded = load_path_uses(&uses_path_for(&registry))[&store].at;
        assert!(unix_seconds() - recorded < 60, "and the use reaches the disk");
    }

    /// Seconds cannot tell a use apart from the observation it follows: a store
    /// deleted and recreated by a build can be observed missing and used again
    /// within one second.
    #[test]
    fn a_path_used_after_it_was_observed_is_kept_even_within_the_same_second() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("registry-used-since");
        let registry = dir.0.join("registry");
        let store = store_in(&dir, "store");
        std::fs::write(&registry, format!("{store}\ttuist/app\n")).unwrap();
        std::fs::write(uses_path_for(&registry), format!("{store}\t{}\n", unix_seconds())).unwrap();
        let proxy = registry_proxy(&registry);
        let observed = proxy.observe_paths();

        proxy.resolve_instance(&store, "");
        proxy.forget_paths(
            observed
                .into_iter()
                .map(|(cas_path, path_use)| (cas_path, path_use, "gone".to_string()))
                .collect(),
            unix_seconds(),
        );

        assert_eq!(proxy.resolve_instance(&store, "").as_deref(), Some("tuist/app"));
    }

    /// A spooled record is only published through the path's routing, by the
    /// sweep or by a drain that declares no instance.
    #[test]
    fn a_path_whose_spool_holds_publications_is_kept_past_the_window_until_it_drains() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("registry-spooled");
        let registry = dir.0.join("registry");
        let store = store_in(&dir, "store");
        std::fs::write(&registry, format!("{store}\ttuist/app\n")).unwrap();
        let unused = format!("{store}\t{}\n", a_day_past_the_forget_window());
        std::fs::write(uses_path_for(&registry), unused).unwrap();
        let record = spool_dir(&store).join("record");
        std::fs::create_dir_all(spool_dir(&store)).unwrap();
        std::fs::write(&record, b"record").unwrap();
        let proxy = registry_proxy(&registry);

        proxy.forget_unused_paths();

        assert_eq!(proxy.drain_instance(&store, "").as_deref(), Some("tuist/app"));
        std::fs::remove_file(&record).unwrap();
        proxy.forget_unused_paths();
        assert_eq!(proxy.drain_instance(&store, ""), None);
    }

    /// Resolves run on the build's serial task-setup path, so a use of a path
    /// that is already registered stays in memory until the maintenance loop.
    #[test]
    fn using_a_registered_path_writes_nothing_until_its_use_is_due_to_be_recorded() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("registry-cheap-use");
        let registry = dir.0.join("registry");
        let store = store_in(&dir, "store");
        std::fs::write(&registry, format!("{store}\ttuist/app\n")).unwrap();
        let uses = uses_path_for(&registry);
        let recorded = format!("{store}\t{}\n", unix_seconds() - 60);
        std::fs::write(&uses, &recorded).unwrap();
        let proxy = registry_proxy(&registry);

        for _ in 0..3 {
            proxy.resolve_instance(&store, "tuist/app");
            proxy.resolve_instance(&store, "");
        }
        proxy.forget_unused_paths();

        assert_eq!(std::fs::read_to_string(&uses).unwrap(), recorded);
    }

    /// A store several projects share keeps every project's limit for as long as
    /// any of them uses it, and a project whose every path is forgotten keeps its
    /// recorded policy for the next build to find.
    #[test]
    fn forgetting_paths_drops_no_project_from_a_store_in_use_or_from_the_sources_registry() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("registry-sources");
        let registry = dir.0.join("registry");
        let shared = store_in(&dir, "shared");
        let idle = store_in(&dir, "idle");
        let sources = r#"{"tuist/bounded":{"storeSizeLimit":1073741824,"upload":false},"tuist/unbounded":{},"tuist/idle":{"upload":false}}"#;
        std::fs::write(sources_path_for(&registry), sources).unwrap();
        std::fs::write(
            &registry,
            format!("{shared}\ttuist/bounded\n{shared}\ttuist/unbounded\n{idle}\ttuist/idle\n"),
        )
        .unwrap();
        std::fs::write(
            uses_path_for(&registry),
            format!(
                "{shared}\t{}\n{idle}\t{}\n",
                a_day_past_the_forget_window(),
                a_day_past_the_forget_window()
            ),
        )
        .unwrap();
        let proxy = registry_proxy(&registry);

        proxy.resolve_instance(&shared, "tuist/unbounded");
        proxy.forget_unused_paths();

        assert_eq!(proxy.resolve_instance(&idle, ""), None);
        assert_eq!(proxy.store_size_limit(&shared), Some(1024 * 1024 * 1024));
        assert_eq!(
            registry_proxy(&registry).store_size_limit(&shared),
            Some(1024 * 1024 * 1024),
            "a restart still bounds the shared store by the limit of a project that has not built into it lately"
        );
        assert_eq!(std::fs::read_to_string(sources_path_for(&registry)).unwrap(), sources);
        proxy.resolve_instance(&idle, "tuist/idle");
        assert!(!proxy.upload_enabled("tuist/idle"));
    }

    /// Why the prune is an op on the proxy rather than something its caller can
    /// do on its own: only the holder of a store's handle can rotate it.
    #[test]
    fn a_prune_alongside_a_live_handle_cannot_rotate_the_chain() {
        if run_in_cas_subprocess() {
            return;
        }
        const LIMIT: u64 = 1024 * 1024;
        let dir = TempCasDir::new("prune-held");
        let state = path_state_for(&dir.path());
        fill_to(state, &dir, 24 * 1024 * 1024);
        let before = generations(&dir);

        let pruned = prune_store(&dir.path(), LIMIT).unwrap();
        assert_eq!(generations(&dir), before);
        assert!(pruned.held_open);

        // The same store, pruned by the handle's owner.
        state.prune_ondisk(LIMIT).unwrap();
        assert_ne!(
            generations(&dir),
            before,
            "the holder of the handle is the one that can rotate the chain"
        );
    }

    /// The idle gate reads `last_used`, and a build that has finished planning
    /// does nothing but demand fetches. If they do not count as activity, the
    /// machine looks idle exactly while it is most bandwidth-bound.
    #[test]
    fn a_demand_fetch_counts_as_the_machine_being_busy() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("busy-fetch");
        let state = path_state_for(&dir.path());
        let proxy = test_proxy();
        // A sentinel rather than 0: the proxy's epoch is fresh here, so a real
        // stamp is ~0ms and would be indistinguishable from never having run.
        state.last_used.store(u64::MAX, Ordering::Relaxed);

        let _ = proxy.fetch_object(state, &dir.path(), "", &[0xAB; 32]);

        assert!(
            state.last_used.load(Ordering::Relaxed) < u64::MAX,
            "a demand fetch must keep the machine marked busy, or the idle gate \
             starts competing with the build it is meant to avoid"
        );
    }

    /// The reclaim path only works if a trunk hit can still be asked for after a
    /// feature hit for the same action. On a shared runner that ordering is
    /// routine, and a dedup keyed on the action alone would suppress the trunk
    /// hit for the proxy's lifetime, quietly disabling the mechanism the whole
    /// scoping leans on.
    #[test]
    fn a_refresh_is_distinct_per_instance_and_per_tag() {
        let dir = std::env::temp_dir().join(format!("tuist-refresh-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).expect("temp dir");
        let registry = dir.join("registry");
        let sources = sources_path_for(&registry);
        let record = |branch: &str| {
            std::fs::write(
                &sources,
                format!(
                    r#"{{"tuist/one":{{"trunk":"main","branch":"{branch}"}},"tuist/two":{{"trunk":"main","branch":"{branch}"}}}}"#
                ),
            )
            .expect("write sources");
        };
        record("feature");

        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            String::new(),
            Some(registry),
            None,
        );
        let manifest = vec![ManifestEntry {
            llcas_digest: vec![0xAA],
            blob: reapi::Digest {
                hash: "bb".repeat(32),
                size_bytes: 7,
            },
            contents: None,
        }];
        let queued = || proxy.view_refresh.lock().unwrap().len();
        let one = proxy.remote_for("tuist/one");

        proxy.queue_view_refresh(&one, "tuist/one", b"shared-key", &manifest);
        assert_eq!(queued(), 1);
        // Same everything: the second one is the same work.
        proxy.queue_view_refresh(&one, "tuist/one", b"shared-key", &manifest);
        assert_eq!(queued(), 1, "an identical refresh is not queued twice");

        // Same action, another project. Keys collide across instances.
        let two = proxy.remote_for("tuist/two");
        proxy.queue_view_refresh(&two, "tuist/two", b"shared-key", &manifest);
        assert_eq!(queued(), 2, "another project's identical key is its own refresh");

        // The trunk job now takes a hit on the key the feature job refreshed.
        record("main");
        proxy.source_cache.lock().unwrap().clear();
        proxy.queue_view_refresh(&one, "tuist/one", b"shared-key", &manifest);
        assert_eq!(
            queued(),
            3,
            "a trunk hit reclaims a key a feature hit refreshed first: suppressing \
             it would disable the reclaim path entirely"
        );

        std::fs::remove_dir_all(&dir).ok();
    }

    /// The remote here cannot be reached, so the drain fails, which is the point:
    /// a refresh that did not happen must be askable again.
    #[test]
    fn a_failed_refresh_can_be_asked_for_again() {
        let dir = std::env::temp_dir().join(format!("tuist-refresh-fail-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).expect("temp dir");
        let registry = dir.join("registry");
        std::fs::write(
            sources_path_for(&registry),
            r#"{"tuist/one":{"trunk":"main","branch":"main"}}"#,
        )
        .expect("write sources");

        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            String::new(),
            Some(registry),
            None,
        );
        let manifest = vec![ManifestEntry {
            llcas_digest: vec![0xAA],
            blob: reapi::Digest {
                hash: "bb".repeat(32),
                size_bytes: 7,
            },
            contents: None,
        }];
        let one = proxy.remote_for("tuist/one");

        proxy.queue_view_refresh(&one, "tuist/one", b"key", &manifest);
        assert_eq!(proxy.view_refresh.lock().unwrap().len(), 1);
        proxy.refresh_view_keys();
        assert_eq!(
            proxy.view_refresh.lock().unwrap().len(),
            0,
            "the failed item is dropped from the queue"
        );

        proxy.queue_view_refresh(&one, "tuist/one", b"key", &manifest);
        assert_eq!(
            proxy.view_refresh.lock().unwrap().len(),
            1,
            "and it can be queued again, which is what the retry comment promises"
        );

        std::fs::remove_dir_all(&dir).ok();
    }

    /// `upload: false` has to hold for the whole build, and only the proxy can
    /// make it. The plugin checks a compiler option, which reaches Swift;
    /// swift-build's Clang caching creates its CAS with a plugin path and NO
    /// options, so that lane never sees the project's answer and asks to publish
    /// regardless. Its records arrive at `enqueue_publish`, and so do the
    /// sweeper's, which is why the refusal lives there and not in the client.
    #[test]
    fn a_read_only_project_publishes_nothing_and_refreshes_nothing() {
        let dir = std::env::temp_dir().join(format!("tuist-upload-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).expect("temp dir");
        let registry = dir.join("registry");
        let sources = sources_path_for(&registry);
        std::fs::write(
            &sources,
            r#"{"tuist/reader":{"trunk":"main","upload":false},"tuist/writer":{"trunk":"main"}}"#,
        )
        .expect("write sources");

        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            String::new(),
            Some(registry),
            None,
        );
        let captured: Arc<Mutex<Vec<Vec<u8>>>> = Arc::new(Mutex::new(Vec::new()));
        let sink = Arc::clone(&captured);
        proxy
            .publisher
            .configure(1, move |item| sink.lock().unwrap().push(item));

        // What the Clang lane does: it never saw the option, so it asks.
        proxy.enqueue_publish("/cas", "tuist/reader", "/spool/from-the-clang-lane");
        proxy
            .publisher
            .drain_stop_timeout(std::time::Duration::from_secs(10));
        assert!(
            captured.lock().unwrap().is_empty(),
            "a project that opted out publishes nothing, however the record got here"
        );

        let manifest = vec![ManifestEntry {
            llcas_digest: vec![0xAA],
            blob: reapi::Digest {
                hash: "bb".repeat(32),
                size_bytes: 7,
            },
            contents: None,
        }];
        let remote = proxy.remote_for("tuist/reader");
        proxy.queue_view_refresh(&remote, "tuist/reader", b"key-1", &manifest);
        assert_eq!(
            proxy.view_refresh.lock().unwrap().len(),
            0,
            "and it does not write on the proxy's own initiative either"
        );

        // A project that did not opt out is untouched.
        let remote = proxy.remote_for("tuist/writer");
        proxy.queue_view_refresh(&remote, "tuist/writer", b"key-2", &manifest);
        assert_eq!(proxy.view_refresh.lock().unwrap().len(), 1);

        std::fs::remove_dir_all(&dir).ok();
    }

    /// `tuist setup cache` changes a project's upload policy by replacing the
    /// sources registry, and leaves a proxy that is already running in place. The
    /// build the job runs next starts publishing seconds later, well inside the
    /// TTL, so a memo still holding the previous job's policy would publish a
    /// read-only job's outputs, or drop an uploading job's.
    #[test]
    fn a_replaced_upload_policy_applies_to_the_next_publication_over_the_socket() {
        let dir = std::env::temp_dir().join(format!("tuist-policy-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).expect("temp dir");
        let registry = dir.join("registry");
        let sources = sources_path_for(&registry);
        // The way setup writes it: staged beside the registry, then renamed over it.
        let record_policy = |upload: bool| {
            let staged = dir.join("registry.sources.staged");
            std::fs::write(
                &staged,
                format!(r#"{{"tuist/lane":{{"trunk":"main","upload":{upload}}}}}"#),
            )
            .expect("stage sources");
            std::fs::rename(&staged, &sources).expect("replace sources");
        };
        record_policy(true);

        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            String::new(),
            Some(registry),
            None,
        );
        let captured: Arc<Mutex<Vec<Vec<u8>>>> = Arc::new(Mutex::new(Vec::new()));
        let sink = Arc::clone(&captured);
        proxy
            .publisher
            .configure(1, move |item| sink.lock().unwrap().push(item));
        let socket_path = dir.join("proxy.sock");
        let listener = std::os::unix::net::UnixListener::bind(&socket_path).expect("bind");
        std::thread::spawn(move || proxy.serve(listener));
        let client = crate::proxy_proto::ProxyClient {
            socket_path: socket_path.to_string_lossy().into_owned(),
        };

        let spool = dir.join("cas").join("tuist-spool");
        std::fs::create_dir_all(&spool).expect("spool");
        let cas_path = dir.join("cas").to_string_lossy().into_owned();
        let publish = |name: &str| {
            let record = spool.join(name);
            std::fs::write(&record, b"record").expect("record");
            client
                .publish(&cas_path, "tuist/lane", &record.to_string_lossy())
                .expect("the proxy answers");
            record
        };
        let published = |count: usize| {
            let deadline = Instant::now() + Duration::from_secs(10);
            while captured.lock().unwrap().len() < count && Instant::now() < deadline {
                std::thread::sleep(Duration::from_millis(10));
            }
            captured.lock().unwrap().len()
        };

        publish("from-the-uploading-job");
        assert_eq!(published(1), 1, "an uploading project publishes");

        // The read-only job's setup, moments after the uploading job's build
        // read the policy.
        record_policy(false);
        let withheld = publish("from-the-read-only-job");
        assert!(
            wait_until_gone(&withheld),
            "the very next publication is refused, not the first one after the TTL"
        );

        record_policy(true);
        publish("from-the-next-uploading-job");
        assert_eq!(published(2), 2, "and turning uploads back on holds just as soon");

        proxy
            .publisher
            .drain_stop_timeout(std::time::Duration::from_secs(10));
        let records: Vec<String> = captured
            .lock()
            .unwrap()
            .iter()
            .map(|item| {
                let (_, rest) = take_u16_field(item).expect("instance");
                let (_, rest) = take_u16_field(rest).expect("cas path");
                let (_, rest) = take_u16_field(rest).expect("branch");
                let (_, record) = take_u16_field(rest).expect("trunk");
                String::from_utf8_lossy(record).into_owned()
            })
            .collect();
        assert!(records[0].ends_with("from-the-uploading-job"), "{records:?}");
        assert!(records[1].ends_with("from-the-next-uploading-job"), "{records:?}");

        std::fs::remove_dir_all(&dir).ok();
    }

    /// The memo's other half: a context whose sources fingerprint still matches
    /// the file on disk is trusted, but only for GIT_CONTEXT_TTL, which is what
    /// bounds a change the fingerprint cannot show and retries a registry that
    /// could not be read.
    #[test]
    fn a_memoized_policy_is_reread_when_the_registry_changes_or_the_ttl_runs_out() {
        let dir = std::env::temp_dir().join(format!("tuist-policy-ttl-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).expect("temp dir");
        let registry = dir.join("registry");
        let sources = sources_path_for(&registry);
        std::fs::write(&sources, r#"{"tuist/lane":{"trunk":"main","upload":true}}"#)
            .expect("write sources");
        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            String::new(),
            Some(registry),
            None,
        );
        // A memo that disagrees with the file it was read from: what a change
        // the sources fingerprint cannot show looks like.
        let contradict_the_registry = || {
            proxy
                .source_cache
                .lock()
                .unwrap()
                .get_mut("tuist/lane")
                .expect("memoized")
                .upload = false;
        };

        assert!(proxy.upload_enabled("tuist/lane"));
        contradict_the_registry();
        assert!(
            !proxy.upload_enabled("tuist/lane"),
            "an unchanged registry is not read again inside the TTL"
        );

        proxy
            .source_cache
            .lock()
            .unwrap()
            .get_mut("tuist/lane")
            .expect("memoized")
            .read_at = Instant::now()
            .checked_sub(GIT_CONTEXT_TTL + Duration::from_secs(1))
            .expect("an instant older than the TTL");
        assert!(proxy.upload_enabled("tuist/lane"), "past the TTL it is read again");

        contradict_the_registry();
        // Rewritten in place with the same bytes: a new fingerprint all the same.
        std::fs::write(&sources, r#"{"tuist/lane":{"trunk":"main","upload":true}}"#)
            .expect("rewrite sources");
        assert!(
            proxy.upload_enabled("tuist/lane"),
            "a registry written since the memo is read again inside the TTL"
        );

        std::fs::remove_dir_all(&dir).ok();
    }

    /// The case withholding cannot address: the root is ALREADY on disk, so it
    /// never enters the loop (`missing` filters out whatever `is_local` answers
    /// yes for) and there is nothing to withhold. An earlier pass or a demand
    /// load put it there, and this pass then fails to complete its closure. The
    /// read guard's probe passes and the association is recorded over the hole,
    /// which makes this the shape most worth counting, not the least.
    #[test]
    fn an_incomplete_closure_under_an_already_local_root_is_counted() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("root-already-local");
        let state = path_state_for(&dir.path());
        let proxy = test_proxy();
        let remote = proxy.remote_for("tuist/already-local");
        let observed = state.gen_counter.load(Ordering::SeqCst);

        let [root, child] = digests_for([b"root", b"child"]);
        let root_entry = ManifestEntry {
            llcas_digest: root.clone(),
            blob: reapi::Digest { hash: "1a".repeat(32), size_bytes: 4 },
            contents: Some(reapi::compress_frame(&reapi::encode_frame(&[], b"root"))),
        };

        // First pass: the root alone, which lands.
        proxy
            .materialize_manifest(&remote, state, &[root_entry.clone()], observed)
            .expect("materialize");
        assert!(proxy.is_local(state, observed, &root), "the root is on disk now");

        // Second pass over the same key, now with a child that cannot decode.
        let manifest = vec![
            root_entry,
            ManifestEntry {
                llcas_digest: child.clone(),
                blob: reapi::Digest { hash: "1b".repeat(32), size_bytes: 5 },
                contents: Some(b"not a frame".to_vec()),
            },
        ];
        proxy
            .materialize_manifest(&remote, state, &manifest, observed)
            .expect("materialize");

        assert!(!proxy.is_local(state, observed, &child), "the child still did not land");
        assert!(
            proxy.is_local(state, observed, &root),
            "and the root stays present, because this pass never had it to withhold"
        );
        assert_eq!(
            state.stats_incomplete_closures.load(Ordering::Relaxed),
            1,
            "so it must be COUNTED: keying the report off the withhold alone left \
             the one case the read guard cannot catch as the only silent one"
        );
    }

    /// The root can also fail on its own terms, and nothing runs after it: the
    /// withhold decision is made at its turn in the loop, so deciding there left
    /// a corrupt root uncounted and unlogged. Its children landing is exactly
    /// what makes this case distinct, and why it reports a different reason than
    /// a withhold: retrying is pointless until the remote can serve the root.
    #[test]
    fn a_root_that_fails_on_its_own_is_still_reported() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("corrupt-root");
        let state = path_state_for(&dir.path());
        let proxy = test_proxy();
        let remote = proxy.remote_for("tuist/corrupt-root");
        let observed = state.gen_counter.load(Ordering::SeqCst);

        // The child is sound and the ROOT is the undecodable one, which is the
        // inverse of the case above.
        let [root, child] = digests_for([b"root", b"child"]);
        let manifest = vec![
            ManifestEntry {
                llcas_digest: root.clone(),
                blob: reapi::Digest { hash: "ee".repeat(32), size_bytes: 4 },
                contents: Some(b"not a frame".to_vec()),
            },
            ManifestEntry {
                llcas_digest: child.clone(),
                blob: reapi::Digest { hash: "ff".repeat(32), size_bytes: 5 },
                contents: Some(reapi::compress_frame(&reapi::encode_frame(&[], b"child"))),
            },
        ];

        proxy
            .materialize_manifest(&remote, state, &manifest, observed)
            .expect("a corrupt root is not an error either, it is the case being handled");

        assert!(proxy.is_local(state, observed, &child), "the child landed");
        assert!(
            !proxy.is_local(state, observed, &root),
            "and the root did not, so no association can be recorded over it"
        );
        assert_eq!(
            state.stats_incomplete_closures.load(Ordering::Relaxed),
            1,
            "the root failing on its own must be counted too: it is the store's \
             most consequential outcome, and deciding this at the root's turn in \
             the loop reported only the case where a CHILD was skipped"
        );
    }

    /// Skipping a node is a designed outcome here, so "root present, child
    /// absent" is reachable without any prune — and invisible to a reader, whose
    /// guard probes the ROOT and nothing deeper. Storing the root last, and only
    /// when the rest of its closure landed, is what makes that probe mean
    /// "complete". Without it this manifest publishes a root over a hole.
    #[test]
    fn an_incomplete_closure_withholds_its_root() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("incomplete-closure");
        let state = path_state_for(&dir.path());
        let proxy = test_proxy();
        let remote = proxy.remote_for("tuist/incomplete");
        let observed = state.gen_counter.load(Ordering::SeqCst);

        // Root first, as an ActionResult's output order puts it. Both arrive
        // inlined, so nothing is fetched and the remote is never consulted; the
        // child's bytes are not a frame, which is one of the ways a node is
        // skipped.
        let [root, child] = digests_for([b"root", b"child"]);
        let manifest = vec![
            ManifestEntry {
                llcas_digest: root.clone(),
                blob: reapi::Digest { hash: "aa".repeat(32), size_bytes: 4 },
                contents: Some(reapi::compress_frame(&reapi::encode_frame(&[], b"root"))),
            },
            ManifestEntry {
                llcas_digest: child.clone(),
                blob: reapi::Digest { hash: "bb".repeat(32), size_bytes: 4 },
                contents: Some(b"not a frame".to_vec()),
            },
        ];

        proxy
            .materialize_manifest(&remote, state, &manifest, observed)
            .expect("a skipped node is not an error, it is the case being handled");

        assert!(
            !proxy.is_local(state, observed, &root),
            "the root must NOT be published when a node in its closure was skipped: \
             a later get probes only the root, so storing it here is what turns an \
             incomplete graph into a hit that fails at load on the child"
        );
        assert!(!proxy.is_local(state, observed, &child), "and the child did not land");
        assert_eq!(
            state.stats_incomplete_closures.load(Ordering::Relaxed),
            1,
            "and the condition is counted rather than silent -- it was the silence \
             that let this go undiagnosed"
        );
    }

    /// The other half: withholding must be conditional, or no graph would ever
    /// become locally resolvable and every build would re-resolve every key.
    #[test]
    fn a_complete_closure_publishes_its_root() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("complete-closure");
        let state = path_state_for(&dir.path());
        let proxy = test_proxy();
        let remote = proxy.remote_for("tuist/complete");
        let observed = state.gen_counter.load(Ordering::SeqCst);

        let [root, child] = digests_for([b"root", b"child"]);
        let manifest = vec![
            ManifestEntry {
                llcas_digest: root.clone(),
                blob: reapi::Digest { hash: "cc".repeat(32), size_bytes: 4 },
                contents: Some(reapi::compress_frame(&reapi::encode_frame(&[], b"root"))),
            },
            ManifestEntry {
                llcas_digest: child.clone(),
                blob: reapi::Digest { hash: "dd".repeat(32), size_bytes: 5 },
                contents: Some(reapi::compress_frame(&reapi::encode_frame(&[], b"child"))),
            },
        ];

        proxy
            .materialize_manifest(&remote, state, &manifest, observed)
            .expect("materialize");

        assert!(proxy.is_local(state, observed, &child), "the child landed");
        assert!(
            proxy.is_local(state, observed, &root),
            "so the root is published and the key resolves locally next build"
        );
        assert_eq!(state.stats_incomplete_closures.load(Ordering::Relaxed), 0);
    }

    #[test]
    fn prepare_action_restores_retained_instructions_after_the_guard_completed() {
        if run_in_cas_subprocess() {
            return;
        }
        let source_dir = TempCasDir::new("prepare-retained-source");
        let source = path_state_for(&source_dir.path());
        let child = store_probe_object(source, b"retained-child");
        let root =
            store_probe_object_with_refs(source, b"retained-root", std::slice::from_ref(&child));
        let cache = replay_cache::start();
        let dir = TempCasDir::new("prepare-retained-target");
        let proxy = Proxy::new(
            cache.url.clone(),
            TokenProvider::from_env(),
            crate::upstream_path(),
            Some(dir.0.join("registry")),
            None,
        );
        let remote = proxy.remote_for("tuist/retained");
        let (manifest, encoded) = walk_closure(source, &root, &remote).unwrap();
        remote
            .batch_update(
                manifest
                    .iter()
                    .zip(encoded)
                    .map(|(entry, (bytes, _))| (entry.blob.clone(), bytes.unwrap()))
                    .collect(),
            )
            .unwrap();
        let state = opened_path_state(proxy, &dir.path());
        register_instructions(state, &manifest);
        state
            .withheld_roots
            .lock()
            .unwrap()
            .insert(root.clone(), vec![child.clone()]);
        assert!(proxy
            .fetch_object(state, &dir.path(), "tuist/retained", &root)
            .unwrap());
        assert!(state.graph_present(&root));
        assert!(!state.withheld_roots.lock().unwrap().contains_key(&root));

        dir.wipe();
        assert!(wait_until_serving(proxy, state));
        assert!(!state.load_present(&root));
        assert!(state.fetchable(&root));
        assert!(!state.withheld_roots.lock().unwrap().contains_key(&root));
        // A prune can leave retained instructions without a closure guard.
        // No bytes are inlined: preparation must fetch them over REAPI.
        let blob_reads = cache.state.blob_reads.load(Ordering::Relaxed);
        let key = b"retained-action";
        state
            .resolved
            .lock()
            .unwrap()
            .insert(key.to_vec(), Resolution::Candidate(root.clone()));
        assert_eq!(
            proxy
                .resolve(&remote, "tuist/retained", state, key, None)
                .unwrap(),
            Some(root.clone())
        );
        let prepare = || {
            let (mut client, server) = UnixStream::pair().unwrap();
            proxy
                .dispatch(
                    Request {
                        version: crate::proxy_proto::PROTOCOL_VERSION,
                        op: OP_PREPARE_ACTION,
                        cas_path: dir.path(),
                        instance: "tuist/retained".into(),
                        payload: root.clone(),
                    },
                    server,
                )
                .unwrap();
            crate::proxy_proto::read_response(&mut client).unwrap().0
        };
        assert_eq!(
            prepare(),
            STATUS_HIT,
            "completed guards must not prevent a later restore"
        );
        assert!(state.graph_present(&root));
        assert!(state.load_present(&child));
        assert!(cache.state.blob_reads.load(Ordering::Relaxed) > blob_reads);
        assert_eq!(state.stats_prepare_retained.load(Ordering::Relaxed), 1);

        dir.wipe();
        assert!(wait_until_serving(proxy, state));
        state
            .pending_objects
            .lock()
            .unwrap()
            .get_mut(&child)
            .unwrap()
            .contents = Some(b"invalid remote frame".to_vec());
        state
            .resolved
            .lock()
            .unwrap()
            .insert(key.to_vec(), Resolution::Candidate(root.clone()));
        assert_eq!(
            prepare(),
            STATUS_MISS,
            "a missing child must still prevent a hit"
        );
        assert!(!state.load_present(&root));
        assert!(!state.load_present(&child));
        let before = cache.state.action_reads.load(Ordering::Relaxed);
        assert_eq!(
            proxy
                .resolve(&remote, "tuist/retained", state, key, None)
                .unwrap(),
            None
        );
        assert!(
            cache.state.action_reads.load(Ordering::Relaxed) > before,
            "a failed preparation must retry the remote, not keep serving the failed candidate"
        );
    }

    #[test]
    fn repeated_wipes_restore_over_reapi_and_failed_preparations_can_recover() {
        if run_in_cas_subprocess() {
            return;
        }
        let cache = replay_cache::start();
        let source_dir = TempCasDir::new("reapi-replay-source");
        let source = path_state_for(&source_dir.path());
        let child = store_probe_object(source, b"remote-child");
        let root = store_probe_object_with_refs(source, b"remote-root", &[child]);
        let dir = TempCasDir::new("reapi-replay-target");
        let proxy = Proxy::new(
            cache.url.clone(),
            TokenProvider::from_env(),
            crate::upstream_path(),
            Some(dir.0.join("registry")),
            None,
        );
        let remote = proxy.remote_for("tuist/replay");
        let (manifest, encoded) = walk_closure(source, &root, &remote).unwrap();
        let blobs: Vec<_> = manifest
            .iter()
            .zip(encoded)
            .map(|(entry, (bytes, _))| (entry.blob.clone(), bytes.unwrap()))
            .collect();
        let key = b"remote-replay-action";
        remote.batch_update(blobs.clone()).unwrap();
        remote.update_action(key, &manifest, None, None).unwrap();
        let state = opened_path_state(proxy, &dir.path());
        let wait_materializer = || {
            let deadline = Instant::now() + Duration::from_secs(10);
            while proxy.warming(&dir.path()) {
                assert!(Instant::now() < deadline, "materializer did not finish");
                std::thread::sleep(Duration::from_millis(2));
            }
        };

        for round in 0..4 {
            if round > 0 {
                dir.wipe();
            }
            let before = cache.state.action_reads.load(Ordering::Relaxed);
            assert_eq!(
                proxy
                    .resolve(&remote, "tuist/replay", state, key, None)
                    .unwrap(),
                Some(root.clone())
            );
            assert!(
                cache.state.action_reads.load(Ordering::Relaxed) > before,
                "wipe {round} must refresh the action manifest, not reuse a stale candidate"
            );
            wait_materializer();
            assert!(
                state.graph_present(&root),
                "wipe {round} must rebuild the complete graph"
            );
            assert!(!state.withheld_roots.lock().unwrap().contains_key(&root));
            assert!(proxy
                .prepare_action(state, &dir.path(), "tuist/replay", &root)
                .unwrap());
        }
        assert!(
            cache.state.blob_reads.load(Ordering::Relaxed) >= 4,
            "restores must use blob RPCs, not reinserted inline bytes"
        );

        dir.wipe();
        cache.state.blobs.lock().unwrap().clear();
        assert_eq!(
            proxy
                .resolve(&remote, "tuist/replay", state, key, None)
                .unwrap(),
            Some(root.clone())
        );
        wait_materializer();
        assert!(!proxy
            .prepare_action(state, &dir.path(), "tuist/replay", &root)
            .unwrap());
        assert!(
            !state.load_present(&root),
            "unavailable descendants must not leave a persisted root"
        );
        let before = cache.state.action_reads.load(Ordering::Relaxed);
        let generation = state.gen_counter.load(Ordering::SeqCst);
        remote.batch_update(blobs).unwrap();
        use sha2::{Digest, Sha256};
        let hash: [u8; 32] = Sha256::digest(key).into();
        let snapshot = Snapshot {
            nodes: manifest
                .iter()
                .map(|entry| (entry.llcas_digest.clone(), entry.blob.clone()))
                .collect(),
            node_index: HashMap::new(),
            keys: HashMap::from([(hash, (0..manifest.len() as u32).collect())]),
            key_order: vec![hash],
            watermark: 0,
        };
        assert_eq!(
            proxy
                .resolve(&remote, "tuist/replay", state, key, Some(&snapshot))
                .unwrap(),
            Some(root.clone())
        );
        assert!(
            cache.state.action_reads.load(Ordering::Relaxed) > before,
            "a failed candidate must bypass the snapshot and refresh remote metadata"
        );
        assert_eq!(
            state.gen_counter.load(Ordering::SeqCst),
            generation,
            "a failed preparation must not invalidate every other action's local marks"
        );
        wait_materializer();
        assert!(proxy
            .prepare_action(state, &dir.path(), "tuist/replay", &root)
            .unwrap());
        assert!(state.graph_present(&root));
    }

    #[test]
    fn successful_preparation_and_publication_clear_failed_root_marks() {
        if run_in_cas_subprocess() {
            return;
        }
        let cache = replay_cache::start();
        let dir = TempCasDir::new("prepare-publish-recovery");
        let proxy = Proxy::new(
            cache.url.clone(),
            TokenProvider::from_env(),
            crate::upstream_path(),
            Some(dir.0.join("registry")),
            None,
        );
        let state = opened_path_state(proxy, &dir.path());
        let root = store_probe_object(state, b"recovered-root");
        let key = b"recovered-action";
        let remote = proxy.remote_for("tuist/recovery");
        state.failed_prepares.lock().unwrap().insert(root.clone());
        assert!(proxy
            .prepare_action(state, &dir.path(), "tuist/recovery", &root)
            .unwrap());
        assert!(
            !state.failed_prepares.lock().unwrap().contains(&root),
            "successful preparation retires a transient failure mark"
        );

        state.failed_prepares.lock().unwrap().insert(root.clone());
        state
            .resolved
            .lock()
            .unwrap()
            .insert(key.to_vec(), Resolution::Candidate(root.clone()));
        let before = cache.state.action_reads.load(Ordering::Relaxed);
        let generation = state.gen_counter.load(Ordering::SeqCst);
        assert_eq!(
            proxy
                .resolve(&remote, "tuist/recovery", state, key, None)
                .unwrap(),
            Some(root.clone())
        );
        assert_eq!(cache.state.action_reads.load(Ordering::Relaxed), before);
        assert_eq!(state.gen_counter.load(Ordering::SeqCst), generation);
        assert!(
            !state.failed_prepares.lock().unwrap().contains(&root),
            "a verified local graph supersedes a failed preparation"
        );

        state.failed_prepares.lock().unwrap().insert(root.clone());
        let path = dir.0.join("publication");
        let record = PublishRecord {
            key: key.to_vec(),
            value_digest: root.clone(),
            spool_path: Some(path.clone()),
        };
        std::fs::write(&path, record.encode_body()).unwrap();
        let item = proxy
            .publish_item_bytes(&dir.path(), "tuist/recovery", path.to_str().unwrap())
            .unwrap();
        proxy.publish_item(&item);
        assert!(!path.exists(), "publication completed");
        assert!(
            !state.failed_prepares.lock().unwrap().contains(&root),
            "successful publication retires the failed preparation mark"
        );
        let before = cache.state.action_reads.load(Ordering::Relaxed);
        assert_eq!(
            proxy
                .resolve(&remote, "tuist/recovery", state, key, None)
                .unwrap(),
            Some(root)
        );
        assert_eq!(cache.state.action_reads.load(Ordering::Relaxed), before);
        assert_eq!(state.gen_counter.load(Ordering::SeqCst), generation);
        assert!(matches!(
            state.resolved.lock().unwrap().get(key.as_slice()),
            Some(Resolution::Hit(_))
        ));
    }

    #[test]
    fn failed_preparations_do_not_reenter_snapshots_after_negative_entries_expire() {
        if run_in_cas_subprocess() {
            return;
        }
        use sha2::{Digest, Sha256};
        let cache = replay_cache::start();
        let source_dir = TempCasDir::new("expired-negative-source");
        let source = path_state_for(&source_dir.path());
        let root = store_probe_object(source, b"unavailable-root");
        let dir = TempCasDir::new("expired-negative-target");
        let proxy = Proxy::new(
            cache.url.clone(),
            TokenProvider::from_env(),
            crate::upstream_path(),
            Some(dir.0.join("registry")),
            None,
        );
        let state = opened_path_state(proxy, &dir.path());
        let remote = proxy.remote_for("tuist/expired-negative");
        let key = b"expired-negative-action";
        let hash: [u8; 32] = Sha256::digest(key).into();
        let (manifest, _) = walk_closure(source, &root, &remote).unwrap();
        let snapshot = Snapshot {
            nodes: manifest
                .iter()
                .map(|entry| (entry.llcas_digest.clone(), entry.blob.clone()))
                .collect(),
            node_index: HashMap::new(),
            keys: HashMap::from([(hash, vec![0])]),
            key_order: vec![hash],
            watermark: 0,
        };
        let expired = Instant::now()
            .checked_sub(NEGATIVE_TTL + Duration::from_secs(1))
            .unwrap();
        state
            .resolved
            .lock()
            .unwrap()
            .insert(key.to_vec(), Resolution::Miss(expired));
        state.failed_prepares.lock().unwrap().insert(root.clone());
        assert_eq!(
            proxy
                .resolve(
                    &remote,
                    "tuist/expired-negative",
                    state,
                    key,
                    Some(&snapshot)
                )
                .unwrap(),
            None
        );
        assert_eq!(state.stats_snapshot_hits.load(Ordering::Relaxed), 0);
        assert_eq!(cache.state.action_reads.load(Ordering::Relaxed), 1);
        assert!(state.failed_prepares.lock().unwrap().contains(&root));
        assert!(!proxy.warming(&dir.path()));
    }

    #[test]
    fn failed_published_values_are_negative_cached_when_the_remote_entry_is_gone() {
        if run_in_cas_subprocess() {
            return;
        }
        let cache = replay_cache::start();
        let source_dir = TempCasDir::new("negative-published-source");
        let root = store_probe_object(
            path_state_for(&source_dir.path()),
            b"unavailable-publication",
        );
        let dir = TempCasDir::new("negative-published-target");
        let proxy = Proxy::new(
            cache.url.clone(),
            TokenProvider::from_env(),
            crate::upstream_path(),
            Some(dir.0.join("registry")),
            None,
        );
        let state = opened_path_state(proxy, &dir.path());
        let remote = proxy.remote_for("tuist/negative-published");
        let key = b"negative-published-action";
        state
            .resolved
            .lock()
            .unwrap()
            .insert(key.to_vec(), Resolution::Hit(root.clone()));
        state.failed_prepares.lock().unwrap().insert(root);
        for _ in 0..2 {
            assert_eq!(
                proxy
                    .resolve(&remote, "tuist/negative-published", state, key, None)
                    .unwrap(),
                None
            );
        }
        assert_eq!(cache.state.action_reads.load(Ordering::Relaxed), 1);
        assert!(matches!(
            state.resolved.lock().unwrap().get(key.as_slice()),
            Some(Resolution::Miss(_))
        ));
    }

    #[test]
    fn a_publication_finishing_after_a_wipe_cannot_restore_a_stale_hit() {
        if run_in_cas_subprocess() {
            return;
        }
        let cache = replay_cache::start();
        let dir = TempCasDir::new("late-publication-wipe");
        let proxy = Proxy::new(
            cache.url.clone(),
            TokenProvider::from_env(),
            crate::upstream_path(),
            Some(dir.0.join("registry")),
            None,
        );
        let state = opened_path_state(proxy, &dir.path());
        let root = store_probe_object(state, b"late-publication-root");
        let remote = proxy.remote_for("tuist/late-publication");
        let key = b"late-publication-action";
        let (manifest, _) = walk_closure(state, &root, &remote).unwrap();
        register_instructions(state, &manifest);
        state
            .resolved
            .lock()
            .unwrap()
            .insert(key.to_vec(), Resolution::Candidate(root.clone()));
        let path = dir.0.join("publication");
        let record = PublishRecord {
            key: key.to_vec(),
            value_digest: root.clone(),
            spool_path: Some(path.clone()),
        };
        std::fs::write(&path, record.encode_body()).unwrap();
        let item = proxy
            .publish_item_bytes(
                &dir.path(),
                "tuist/late-publication",
                path.to_str().unwrap(),
            )
            .unwrap();
        let (started, reached_reply) = std::sync::mpsc::channel();
        let (release, released) = std::sync::mpsc::channel();
        *cache.state.before_action_reply.lock().unwrap() = Some(Box::new(move || {
            started.send(()).unwrap();
            released.recv_timeout(Duration::from_secs(10)).unwrap();
        }));
        let publisher = std::thread::spawn(move || proxy.publish_item(&item));
        reached_reply.recv_timeout(Duration::from_secs(10)).unwrap();
        dir.wipe();
        assert!(wait_until_serving(proxy, state));
        assert!(state.resolved.lock().unwrap().is_empty());
        release.send(()).unwrap();
        publisher.join().unwrap();
        assert!(
            !matches!(
                state.resolved.lock().unwrap().get(key.as_slice()),
                Some(Resolution::Hit(_))
            ),
            "a publication from the deleted store must not bypass materialization in the new store"
        );
        let before = cache.state.action_reads.load(Ordering::Relaxed);
        assert_eq!(
            proxy
                .resolve(&remote, "tuist/late-publication", state, key, None)
                .unwrap(),
            Some(root.clone())
        );
        assert!(cache.state.action_reads.load(Ordering::Relaxed) > before);
        let deadline = Instant::now() + Duration::from_secs(10);
        while proxy.warming(&dir.path()) {
            assert!(Instant::now() < deadline);
            std::thread::sleep(Duration::from_millis(2));
        }
        assert!(
            state.graph_present(&root),
            "local-only lookup must schedule materialization without PREPARE_ACTION"
        );
    }

    #[test]
    fn a_wipe_discards_cached_resolutions_but_an_idle_reopen_preserves_them() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("wipe-resolved");
        let proxy = test_proxy();
        let state = opened_path_state(proxy, &dir.path());
        let value = store_probe_object(state, b"cached-value");
        state
            .resolved
            .lock()
            .unwrap()
            .insert(b"candidate".to_vec(), Resolution::Candidate(value.clone()));
        state
            .resolved
            .lock()
            .unwrap()
            .insert(b"published".to_vec(), Resolution::Hit(value));
        state
            .resolved
            .lock()
            .unwrap()
            .insert(b"miss".to_vec(), Resolution::Miss(Instant::now()));
        state.release();
        assert!(wait_until_serving(proxy, state));
        assert_eq!(
            state.resolved.lock().unwrap().len(),
            3,
            "an idle reopen is not a wipe"
        );

        dir.wipe();
        assert!(wait_until_serving(proxy, state));
        assert!(
            state.resolved.lock().unwrap().is_empty(),
            "a recreated store must perform fresh action lookups and queue materialization again"
        );
    }

    /// Registers fetch instructions the way `commit_and_materialize` does before
    /// it answers, so the tests below drive the production sequence rather than
    /// a materialization with no demand path behind it.
    fn register_instructions(state: &PathState, manifest: &[ManifestEntry]) {
        let mut pending = state.pending_objects.lock().unwrap();
        for entry in manifest {
            pending
                .entry(entry.llcas_digest.clone())
                .or_insert_with(|| PendingFetch {
                    blob: entry.blob.clone(),
                    contents: entry.contents.clone(),
                });
        }
    }

    #[test]
    fn demand_and_background_downloads_record_joinable_output_analytics() {
        if run_in_cas_subprocess() {
            return;
        }
        let source_dir = TempCasDir::new("analytics-source");
        let source = path_state_for(&source_dir.path());
        let child = store_probe_object(source, b"analytics-child");
        let root = store_probe_object_with_refs(source, b"analytics-root", &[child]);
        let remote = test_proxy().remote_for("tuist/analytics");
        let (mut manifest, blobs) = walk_closure(source, &root, &remote).unwrap();
        for (entry, (blob, _)) in manifest.iter_mut().zip(blobs) {
            entry.contents = blob;
        }

        for demand in [true, false] {
            let dir = TempCasDir::new(if demand {
                "analytics-demand"
            } else {
                "analytics-background"
            });
            let database = format!("{}/analytics.db", dir.path());
            let proxy = Proxy::new(
                "http://127.0.0.1:1".into(),
                crate::token::TokenProvider::from_env(),
                crate::upstream_path(),
                None,
                Some(crate::analytics::Analytics::open(&database).unwrap()),
            );
            let state = opened_path_state(proxy, &dir.path());
            register_instructions(state, &manifest);
            if demand {
                assert!(proxy.fetch_object(state, &dir.path(), "", &root).unwrap());
            } else {
                proxy
                    .materialize_manifest(&remote, state, &manifest, 0)
                    .unwrap();
            }

            let conn = rusqlite::Connection::open(&database).unwrap();
            let deadline = Instant::now() + Duration::from_secs(5);
            loop {
                let count: usize = conn
                    .query_row("SELECT count(*) FROM cas_outputs", [], |row| row.get(0))
                    .unwrap();
                if count == manifest.len() {
                    break;
                }
                assert!(
                    Instant::now() < deadline,
                    "demand={demand}: missing output analytics"
                );
                std::thread::sleep(Duration::from_millis(10));
            }
            for entry in &manifest {
                let node_id = source.printed_node_id(&entry.llcas_digest).unwrap();
                let (checksum, size, compressed): (String, i64, i64) = conn
                    .query_row(
                        "SELECT n.checksum, c.size, c.compressed_size FROM nodes n \
                     JOIN cas_outputs c ON c.key = n.checksum WHERE n.key = ?1",
                        [&node_id],
                        |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
                    )
                    .unwrap();
                assert_eq!(checksum, entry.blob.hash.to_uppercase());
                assert_eq!(
                    size,
                    reapi::decompress_frame(entry.contents.as_ref().unwrap())
                        .unwrap()
                        .len() as i64
                );
                assert_eq!(compressed, entry.blob.size_bytes);
            }
        }
    }

    /// Closes the scheduling window between returning a resolve hit and
    /// starting its materializer. The graph and digests come from Apple's CAS;
    /// only the worker schedule and a failed child decode are injected. Both
    /// snapshot hits and per-key hits enter `commit_and_materialize` here.
    #[test]
    fn demand_loads_never_persist_an_incomplete_graph() {
        if run_in_cas_subprocess() {
            return;
        }
        let source_dir = TempCasDir::new("demand-race-source");
        let source = path_state_for(&source_dir.path());
        let child = store_probe_object(source, b"demand-race-child");
        let root = store_probe_object_with_refs(source, b"demand-race-root", &[child.clone()]);
        let encoding_remote = test_proxy().remote_for("tuist/demand-race-source");
        let (mut manifest, blobs) = walk_closure(source, &root, &encoding_remote).expect("complete source graph");
        assert_eq!(manifest.len(), 2);
        assert_eq!(manifest[0].llcas_digest, root, "manifest starts with the root");
        assert_eq!(manifest[1].llcas_digest, child, "fault injection targets the child");
        for (entry, (blob, _)) in manifest.iter_mut().zip(blobs) {
            entry.contents = Some(blob.expect("fresh publisher cache"));
        }

        for (label, demand_first, child_available) in [
            ("demand-first-incomplete", true, false),
            ("materializer-first-incomplete", false, false),
            ("demand-first-complete", true, true),
        ] {
            let dir = TempCasDir::new(label);
            let proxy = test_proxy();
            let state = opened_path_state(proxy, &dir.path());
            let remote = proxy.remote_for("tuist/demand-race");
            let mut manifest = manifest.clone();
            if !child_available {
                manifest[1].contents = Some(b"not a frame".to_vec());
            }

            // Capture the real queued job instead of racing the OS scheduler.
            // The production materializer runs below, at the chosen point.
            let (scheduled, jobs) = std::sync::mpsc::channel();
            proxy.materializer.configure(1, move |item| {
                scheduled.send(item).expect("test is waiting for the job");
            });
            let observed = state.gen_counter.load(Ordering::SeqCst);
            let resolved = proxy
                .commit_and_materialize(&remote, state, b"demand-race-key", manifest, observed)
                .expect("resolve");
            let job = jobs.recv_timeout(Duration::from_secs(5)).expect("queued materialization");
            proxy.materializer.drain_stop_timeout(Duration::from_secs(5));
            assert_eq!(resolved, Some(root.clone()));
            assert!(!state.load_present(&root), "{label}: starts empty");

            if !demand_first {
                proxy.materialize_job(&job);
            }
            let produced = proxy
                .fetch_object(state, &dir.path(), "", &root)
                .expect("demand load");
            if demand_first {
                proxy.materialize_job(&job);
            }

            let root_present = child_available;
            assert_eq!(produced, root_present, "{label}: demand result");
            assert_eq!(state.load_present(&root), root_present, "{label}: root");
            assert_eq!(state.load_present(&child), child_available, "{label}: child");
            assert_eq!(
                state.stats_incomplete_closures.load(Ordering::Relaxed),
                u64::from(!child_available),
                "{label}: materializer observes the incomplete graph"
            );
            let withheld = state.withheld_roots.lock().unwrap().get(&root).cloned();
            assert_eq!(
                withheld,
                (!child_available).then(|| vec![child.clone()]),
                "{label}: both incomplete cases record the missing child"
            );
            let refusals_per_fetch = u64::from(!child_available);
            assert_eq!(
                state.stats_withheld_roots_refused.load(Ordering::Relaxed),
                refusals_per_fetch,
                "{label}: both schedules reach the refusal guard"
            );
            let second_fetch = proxy.fetch_object(state, &dir.path(), "", &root);
            assert_eq!(
                second_fetch,
                Ok(root_present),
                "{label}: repeated demand loads preserve the closure invariant"
            );
            assert_eq!(
                state.stats_withheld_roots_refused.load(Ordering::Relaxed),
                2 * refusals_per_fetch,
                "{label}: both schedules keep refusing the incomplete root"
            );

            // reopen_cas releases the old handle, then opens a replacement.
            // Loading through it bypasses proxy bookkeeping, as a compiler's
            // local load does, so a withheld_roots entry cannot hide this root.
            state.reopen_cas().expect("reopen persisted reader CAS");
            let reopened_root = unsafe { read_node_frame(state, &root) };
            assert_eq!(reopened_root.is_ok(), root_present, "{label}: direct root load");
            if let Ok((_, refs)) = reopened_root {
                assert_eq!(refs, vec![child.clone()], "{label}: real child reference");
            }
            assert_eq!(
                unsafe { read_node_frame(state, &child) }.is_ok(),
                child_available,
                "{label}: replay can load the child only in the healthy control"
            );
            println!(
                "{label}: demand={produced}, persisted root={root_present}, \
                 child={child_available}, withheld={}, second_fetch={second_fetch:?}, refusals={}",
                withheld.is_some(),
                state.stats_withheld_roots_refused.load(Ordering::Relaxed),
            );
        }
    }

    #[test]
    fn demand_repair_checks_descendants_without_a_manifest_guard() {
        if run_in_cas_subprocess() {
            return;
        }
        let source_dir = TempCasDir::new("unguarded-source");
        let source = path_state_for(&source_dir.path());
        let leaf = store_probe_object(source, b"unguarded-leaf");
        let middle = store_probe_object_with_refs(source, b"unguarded-middle", &[leaf.clone()]);
        let root = store_probe_object_with_refs(source, b"unguarded-root", &[middle.clone()]);
        let encoding_remote = test_proxy().remote_for("tuist/unguarded-source");
        let (mut manifest, blobs) = walk_closure(source, &root, &encoding_remote).unwrap();
        for (entry, (blob, _)) in manifest.iter_mut().zip(blobs) {
            entry.contents = Some(blob.unwrap());
        }
        for old_root_present in [false, true] {
            let dir = TempCasDir::new(if old_root_present {
                "unguarded-existing"
            } else {
                "unguarded-empty"
            });
            let state = path_state_for(&dir.path());
            let proxy = test_proxy();
            if old_root_present {
                store_probe_object_with_refs(state, b"unguarded-middle", &[leaf.clone()]);
                store_probe_object_with_refs(state, b"unguarded-root", &[middle.clone()]);
            }
            let mut broken = manifest.clone();
            broken
                .iter_mut()
                .find(|entry| entry.llcas_digest == leaf)
                .unwrap()
                .contents = Some(b"bad frame".to_vec());
            register_instructions(state, &broken);
            assert!(state.withheld_roots.lock().unwrap().is_empty());
            assert!(!proxy.fetch_object(state, &dir.path(), "", &root).unwrap());
            assert!(!state.graph_present(&root));
            assert_eq!(state.load_present(&root), old_root_present);
            assert_eq!(state.load_present(&middle), old_root_present);

            // A later successful blob fetch must repair both an absent graph
            // and an old, physically present root that the proxy cannot delete.
            // Inject the later successful response for the previously bad blob.
            state.pending_objects.lock().unwrap().remove(&leaf);
            register_instructions(state, &manifest);
            assert!(proxy.fetch_object(state, &dir.path(), "", &root).unwrap());
            state.reopen_cas().unwrap();
            assert!(state.graph_present(&root));
        }
    }

    #[test]
    fn materialization_orders_shared_descendants_before_every_parent() {
        if run_in_cas_subprocess() {
            return;
        }
        let source_dir = TempCasDir::new("shared-source");
        let source = path_state_for(&source_dir.path());
        let leaf = store_probe_object(source, b"shared-leaf");
        let left = store_probe_object_with_refs(source, b"shared-left", &[leaf.clone()]);
        let right =
            store_probe_object_with_refs(source, b"shared-right", &[left.clone(), leaf.clone()]);
        let root = store_probe_object_with_refs(source, b"shared-root", &[left.clone(), right.clone()]);
        let encoding_remote = test_proxy().remote_for("tuist/shared-source");
        let (mut manifest, blobs) = walk_closure(source, &root, &encoding_remote).unwrap();
        for (entry, (blob, _)) in manifest.iter_mut().zip(blobs) {
            entry.contents = Some(blob.unwrap());
        }
        // Both orders are legal: only the first entry must be the root.
        for reverse in [false, true] {
            let dir = TempCasDir::new(if reverse {
                "shared-reverse"
            } else {
                "shared-forward"
            });
            let state = path_state_for(&dir.path());
            let proxy = test_proxy();
            let remote = proxy.remote_for("tuist/shared");
            let mut ordered = manifest.clone();
            if reverse {
                ordered[1..].reverse();
            }
            let mut broken = ordered.clone();
            broken
                .iter_mut()
                .find(|entry| entry.llcas_digest == leaf)
                .unwrap()
                .contents = Some(b"bad frame".to_vec());
            register_instructions(state, &broken);
            proxy
                .materialize_manifest(&remote, state, &broken, 0)
                .unwrap();
            for digest in [&root, &left, &right, &leaf] {
                assert!(
                    !state.load_present(digest),
                    "no parent may become loadable over a hole"
                );
            }
            register_instructions(state, &ordered);
            proxy
                .materialize_manifest(&remote, state, &ordered, 0)
                .unwrap();
            assert!(state.graph_present(&root));
            assert!(!state.withheld_roots.lock().unwrap().contains_key(&root));
            // A fully local resolve still registers a guard before the queued
            // job runs; an all-local pass must retire it too.
            state
                .withheld_roots
                .lock()
                .unwrap()
                .insert(root.clone(), vec![leaf.clone()]);
            proxy
                .materialize_manifest(&remote, state, &ordered, 0)
                .unwrap();
            assert!(!state.withheld_roots.lock().unwrap().contains_key(&root));
        }
    }

    /// A root and a child whose bytes are not a frame, which is one of the ways
    /// a node is skipped.
    fn incomplete_manifest(root: &[u8], child: &[u8], child_bytes: Vec<u8>) -> Vec<ManifestEntry> {
        vec![
            ManifestEntry {
                llcas_digest: root.to_vec(),
                blob: reapi::Digest { hash: "ee".repeat(32), size_bytes: 4 },
                contents: Some(reapi::compress_frame(&reapi::encode_frame(&[], b"root"))),
            },
            ManifestEntry {
                llcas_digest: child.to_vec(),
                blob: reapi::Digest { hash: "ff".repeat(32), size_bytes: 5 },
                contents: Some(child_bytes),
            },
        ]
    }

    /// Withholding the root in the materializer is only half a guard: the
    /// compiler was already handed the value id, and its demand load asks for
    /// that exact root. The instruction is still registered WITH its inlined
    /// bytes (a skipped node keeps them), so before this guard the demand load
    /// decoded them and put the root back standalone -- over the same hole the
    /// materializer had just refused to publish over.
    ///
    /// That is what makes the state permanent rather than transient: the next
    /// build's root probe passes, the association is recorded, and the ABI has
    /// no delete and refuses a differing re-put.
    #[test]
    fn a_withheld_root_is_not_put_back_by_a_demand_load() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("withheld-root-demand");
        let state = path_state_for(&dir.path());
        let proxy = test_proxy();
        let remote = proxy.remote_for("tuist/withheld");
        let observed = state.gen_counter.load(Ordering::SeqCst);

        let [root, child] = digests_for([b"root", b"child"]);
        let manifest = incomplete_manifest(&root, &child, b"not a frame".to_vec());
        register_instructions(state, &manifest);
        proxy
            .materialize_manifest(&remote, state, &manifest, observed)
            .expect("a skipped node is the case being handled, not an error");
        assert!(
            !proxy.is_local(state, observed, &root),
            "precondition: the root was withheld"
        );

        let produced = proxy
            .fetch_object(state, &dir.path(), "", &root)
            .expect("a declined fetch is an answer, not an error");

        assert!(
            !produced,
            "a demand load must not produce a root whose closure is still \
             incomplete: storing it here is what makes the hole permanent"
        );
        assert!(
            !proxy.is_local(state, observed, &root),
            "and nothing was written, so the next build's root probe still fails \
             and the association is still not recorded"
        );
        assert_eq!(
            state.stats_withheld_roots_refused.load(Ordering::Relaxed),
            1
        );
    }

    #[test]
    fn a_resolve_withholds_its_root_before_the_materializer_starts() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("resolve-before-materializer");
        let state = path_state_for(&dir.path());
        let seed_dir = TempCasDir::new("resolve-root-seed");
        let seed = path_state_for(&seed_dir.path());
        let root = store_probe_object(seed, b"root");
        let child = store_probe_object(seed, b"child");
        let proxy = test_proxy();
        proxy.materializer.drain_stop_timeout(Duration::ZERO);
        let remote = proxy.remote_for("tuist/resolve-before-materializer");
        let manifest = incomplete_manifest(&root, &child, b"not a frame".to_vec());

        assert_eq!(proxy.commit_and_materialize(&remote, state, b"key", manifest, 0).unwrap(), Some(root.clone()));
        assert_eq!(state.withheld_roots.lock().unwrap().get(&root), Some(&vec![child]));
        assert!(!proxy.fetch_object(state, &dir.path(), "", &root).unwrap());
        assert!(!state.load_present(&root), "the demand path must not store a partial graph's root");

        let reopened = path_state_for(&dir.path());
        assert!(reopened.withheld_roots.lock().unwrap().is_empty());
        assert!(!reopened.load_present(&root), "a fresh process must not find a persistent partial root");
    }

    // swift-build prunes the store while a build's first key queries are in
    // flight, and the prune's invalidation advances the generation under them.
    #[test]
    fn a_resolve_that_a_prune_overtakes_still_registers_its_candidate() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("prune-overtakes-resolve");
        let state = path_state_for(&dir.path());
        let seed_dir = TempCasDir::new("prune-overtakes-seed");
        let seed = path_state_for(&seed_dir.path());
        let root = store_probe_object(seed, b"root");
        let child = store_probe_object(seed, b"child");
        let proxy = test_proxy();
        proxy.materializer.drain_stop_timeout(Duration::ZERO);
        let remote = proxy.remote_for("tuist/prune-overtakes-resolve");
        let manifest = incomplete_manifest(&root, &child, b"not a frame".to_vec());
        let observed = state.gen_counter.load(Ordering::SeqCst);
        state.invalidate();

        assert_eq!(
            proxy.commit_and_materialize(&remote, state, b"key", manifest, observed).unwrap(),
            Some(root.clone()),
            "the manifest names the remote's value whatever the prune removed locally"
        );
        assert_eq!(state.withheld_roots.lock().unwrap().get(&root), Some(&vec![child]));
    }

    #[test]
    fn snapshot_candidates_install_the_same_closure_guard() {
        if run_in_cas_subprocess() {
            return;
        }
        use sha2::{Digest, Sha256};
        let dir = TempCasDir::new("snapshot-candidate-guard");
        let state = path_state_for(&dir.path());
        let proxy = test_proxy();
        proxy.materializer.drain_stop_timeout(Duration::ZERO);
        let remote = proxy.remote_for("tuist/snapshot-candidate-guard");
        let [root, child] = digests_for([b"root", b"child"]);
        let key = b"snapshot-candidate";
        let hash: [u8; 32] = Sha256::digest(key).into();
        let snapshot = Snapshot {
            nodes: vec![
                (root.clone(), reapi::blob_digest(b"root")),
                (child.clone(), reapi::blob_digest(b"child")),
            ],
            node_index: HashMap::new(),
            keys: HashMap::from([(hash, vec![0, 1])]),
            key_order: vec![hash],
            watermark: 0,
        };
        for _ in 0..2 {
            assert_eq!(proxy.resolve(&remote, "tuist/snapshot-candidate-guard", state, key, Some(&snapshot)).unwrap(), Some(root.clone()));
            assert_eq!(state.withheld_roots.lock().unwrap().get(&root), Some(&vec![child.clone()]));
            assert!(!state.load_present(&root));
        }
        assert_eq!(state.stats_snapshot_hits.load(Ordering::Relaxed), 1);
        assert_eq!(state.stats_remote_hits.load(Ordering::Relaxed), 0);
    }

    /// The other half, or the guard would turn a recoverable graph into a
    /// permanent miss. The nodes that did not land kept their instructions, so
    /// the demand load repairs exactly those and then produces the root. This is
    /// the per-object repair the materializer's comment promises, narrowed to
    /// the nodes actually owed instead of a transitive walk.
    #[test]
    fn a_withheld_root_is_produced_once_its_closure_is_completed() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("withheld-root-repair");
        let state = path_state_for(&dir.path());
        let proxy = test_proxy();
        let remote = proxy.remote_for("tuist/withheld-repair");
        let observed = state.gen_counter.load(Ordering::SeqCst);

        let [root, child] = digests_for([b"root", b"child"]);
        let manifest = incomplete_manifest(&root, &child, b"not a frame".to_vec());
        register_instructions(state, &manifest);
        proxy
            .materialize_manifest(&remote, state, &manifest, observed)
            .expect("materialize");
        assert!(
            !proxy.is_local(state, observed, &root),
            "precondition: withheld"
        );

        // The writer finished uploading, or the blob was declined under a
        // momentary memory limit and is serveable now.
        state
            .pending_objects
            .lock()
            .unwrap()
            .insert(
                child.clone(),
                PendingFetch {
                    blob: reapi::Digest { hash: "ff".repeat(32), size_bytes: 5 },
                    contents: Some(reapi::compress_frame(&reapi::encode_frame(&[], b"child"))),
                },
            );

        let produced = proxy
            .fetch_object(state, &dir.path(), "", &root)
            .expect("fetch");

        assert!(
            produced,
            "the closure is whole now, so the root is safe to produce"
        );
        assert!(state.load_present(&child), "the repaired child is physically present");
        assert!(state.load_present(&root), "the repaired root is physically present");
        // Two objects went in, the owed node first and the root only after it.
        assert_eq!(
            state.stats_demand_fetched.load(Ordering::Relaxed),
            2,
            "the owed node was produced, and then the root"
        );
        assert_eq!(
            state.stats_withheld_roots_repaired.load(Ordering::Relaxed),
            1
        );
        assert_eq!(
            state.stats_withheld_roots_refused.load(Ordering::Relaxed),
            0
        );
        assert!(
            !state.withheld_roots.lock().unwrap().contains_key(&root),
            "and the record is dropped, so later loads take the plain path"
        );
    }

    /// A materialization that completes what an earlier one could not must drop
    /// the record, or the root stays unproducible on demand for the life of the
    /// proxy even though its closure is whole on disk.
    #[test]
    fn a_completed_closure_clears_an_earlier_withhold() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("withheld-root-cleared");
        let state = path_state_for(&dir.path());
        let proxy = test_proxy();
        let remote = proxy.remote_for("tuist/withheld-cleared");
        let observed = state.gen_counter.load(Ordering::SeqCst);

        let [root, child] = digests_for([b"root", b"child"]);
        let broken = incomplete_manifest(&root, &child, b"not a frame".to_vec());
        register_instructions(state, &broken);
        proxy
            .materialize_manifest(&remote, state, &broken, observed)
            .expect("materialize");
        assert!(
            state.withheld_roots.lock().unwrap().contains_key(&root),
            "precondition: the withhold was recorded"
        );

        let whole = incomplete_manifest(
            &root,
            &child,
            reapi::compress_frame(&reapi::encode_frame(&[], b"child")),
        );
        proxy
            .materialize_manifest(&remote, state, &whole, observed)
            .expect("materialize");

        assert!(
            proxy.is_local(state, observed, &root),
            "the second pass published the root"
        );
        assert!(
            !state.withheld_roots.lock().unwrap().contains_key(&root),
            "so the record must go with it"
        );
    }

    /// The repair has the whole owed list up front, so it must ask for it in one
    /// batch. `demand_fetch` coalesces only with requests already in flight from
    /// OTHER threads, so a serial loop never coalesces with itself and each child
    /// became its own `BatchReadBlobs`. `materialize_manifest` argues against
    /// exactly that fragmentation, with a measurement behind it.
    ///
    /// This covers WHICH nodes go into that batch. Everything left out is left to
    /// the per-child path, which can do things this step must not: recurse into a
    /// nested withheld root, and wait on a snapshot.
    #[test]
    fn a_repair_batches_only_the_owed_nodes_whose_bytes_it_lacks() {
        let on_disk = vec![0xA1];
        let inlined = vec![0xA2];
        let digest_only = vec![0xA3];
        let no_instruction = vec![0xA4];
        let from_publish_cache = vec![0xA5];
        let owed = vec![
            on_disk.clone(),
            inlined.clone(),
            digest_only.clone(),
            no_instruction.clone(),
            from_publish_cache.clone(),
        ];
        let blob_for = |tag: u8| reapi::Digest { hash: format!("{tag:02x}").repeat(32), size_bytes: 4 };

        let wanted = owed_needing_fetch(
            &owed,
            |child| child == on_disk.as_slice(),
            // Every one of these except `no_instruction` names a blob, including
            // the inlined one and the one already on disk. Only the flag and the
            // presence check may exclude them, or the test proves nothing about
            // either.
            |child| match child {
                c if c == on_disk.as_slice() => Some((blob_for(0xA1), false)),
                c if c == inlined.as_slice() => Some((blob_for(0xA2), true)),
                c if c == digest_only.as_slice() => Some((blob_for(0xA3), false)),
                c if c == from_publish_cache.as_slice() => Some((blob_for(0xA5), false)),
                _ => None,
            },
        );

        let requested: Vec<Vec<u8>> = wanted.iter().map(|(child, _)| child.clone()).collect();
        assert_eq!(
            requested,
            vec![digest_only, from_publish_cache],
            "one request carrying every owed node that needs bytes, and nothing \
             that already has them or that only the per-child path can resolve"
        );
    }

    /// The guard must be at least as durable as the instruction that makes the
    /// hazard possible. `invalidate` deliberately RETAINS `pending_objects`
    /// (content-addressed, valid for any incarnation of the store), so clearing
    /// the withhold beside it would leave a wipe or a prune signal with an
    /// instruction that produces the root and nothing saying it must not.
    #[test]
    fn a_wipe_keeps_the_withheld_roots() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("withheld-root-invalidate");
        let state = path_state_for(&dir.path());
        let root = vec![0x51];
        state
            .withheld_roots
            .lock()
            .unwrap()
            .insert(root.clone(), vec![vec![0x52]]);
        state.pending_objects.lock().unwrap().insert(
            root.clone(),
            PendingFetch {
                blob: reapi::Digest { hash: "51".repeat(32), size_bytes: 4 },
                contents: None,
            },
        );

        state.invalidate();

        assert!(
            state.pending_objects.lock().unwrap().contains_key(&root),
            "precondition: the instruction survives invalidation by design"
        );
        assert!(
            state.withheld_roots.lock().unwrap().contains_key(&root),
            "so the withhold must survive it too -- the claim is about what the \
             REMOTE could not produce, which no local wipe changes"
        );
    }

    /// The bound has the same requirement as `invalidate`, and cannot meet it by
    /// dropping the record alone.
    #[test]
    fn dropping_a_withheld_root_on_overflow_drops_its_instruction_too() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("withheld-root-overflow");
        let state = path_state_for(&dir.path());
        let root = vec![0x61];
        let other = vec![0x62];
        state
            .withheld_roots
            .lock()
            .unwrap()
            .insert(root.clone(), vec![vec![0x63]]);
        for digest in [&root, &other] {
            state.pending_objects.lock().unwrap().insert(
                digest.clone(),
                PendingFetch {
                    blob: reapi::Digest { hash: "61".repeat(32), size_bytes: 4 },
                    contents: None,
                },
            );
        }

        state.enforce_withheld_bound(0);

        assert!(state.withheld_roots.lock().unwrap().is_empty(), "the bound was enforced");
        assert!(
            !state.pending_objects.lock().unwrap().contains_key(&root),
            "and the instruction went with it: keeping one without the other is \
             the pre-fix bug, not a smaller version of it"
        );
        assert!(
            state.pending_objects.lock().unwrap().contains_key(&other),
            "while an instruction that was never withheld is untouched"
        );
    }

    /// The pairing has to survive a concurrent recorder, not just a quiet map.
    ///
    /// The earlier version snapshotted the keys, released the lock to clean
    /// `pending_objects`, then re-locked and cleared. A withhold recorded in that
    /// gap was dropped by the clear with its instruction untouched, because it was
    /// never in the snapshot. That is the one state the bound exists to prevent,
    /// and the regime that fills the map is the same regime the materializer pool
    /// is writing to it hardest, so the two coincide.
    ///
    /// Production order is instruction first, then record (`commit_and_materialize`
    /// registers instructions, `materialize_manifest` records the withhold), which
    /// is also the order that exposes the window.
    #[test]
    fn enforcing_the_withheld_bound_never_strands_an_instruction() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("withheld-bound-race");
        let state = path_state_for(&dir.path());
        let root_at = |index: u32| {
            let mut digest = vec![0xC0];
            digest.extend_from_slice(&index.to_le_bytes());
            digest
        };
        let instruction = || PendingFetch {
            blob: reapi::Digest { hash: "c0".repeat(32), size_bytes: 4 },
            contents: None,
        };
        // Enough resident entries that removing their instructions takes real
        // time, which is what made the old window wide enough to hit.
        const RESIDENT: u32 = 2_000;
        const RACING: u32 = 2_000;
        for index in 0..RESIDENT {
            let root = root_at(index);
            state.pending_objects.lock().unwrap().insert(root.clone(), instruction());
            state.withheld_roots.lock().unwrap().insert(root, vec![vec![0xC1]]);
        }

        let recorder = std::thread::spawn(move || {
            for index in RESIDENT..RESIDENT + RACING {
                let root = root_at(index);
                state.pending_objects.lock().unwrap().insert(root.clone(), instruction());
                state.withheld_roots.lock().unwrap().insert(root, vec![vec![0xC1]]);
            }
        });
        while !recorder.is_finished() {
            state.enforce_withheld_bound(0);
        }
        recorder.join().expect("recorder");
        state.enforce_withheld_bound(0);

        // Every root is either fully recorded (record AND instruction) or fully
        // dropped (neither). The forbidden state is an instruction with no record
        // saying its root must not be produced.
        let withheld = state.withheld_roots.lock().unwrap();
        let pending = state.pending_objects.lock().unwrap();
        let stranded: Vec<u32> = (0..RESIDENT + RACING)
            .filter(|index| {
                let root = root_at(*index);
                pending.contains_key(&root) && !withheld.contains_key(&root)
            })
            .collect();
        assert!(
            stranded.is_empty(),
            "{} root(s) kept an instruction after their withhold was dropped, so a \
             demand load could put them back over their own hole: first few {:?}",
            stranded.len(),
            &stranded[..stranded.len().min(5)]
        );
    }

    /// Materialization can fail before it ever reaches its own bookkeeping: the
    /// batch read and every `store_node` are `?`-returns, and by then
    /// `commit_and_materialize` has already registered this root's instruction
    /// WITH its inlined bytes. Recording the withhold only at the end therefore
    /// left every error path exactly as exposed as before the guard existed.
    #[test]
    fn a_materialization_that_fails_still_withholds_its_root() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("withheld-root-error");
        let state = path_state_for(&dir.path());
        let proxy = test_proxy();
        // Nothing is listening on this endpoint, so the batch read fails.
        let remote = proxy.remote_for("tuist/failing");
        let observed = state.gen_counter.load(Ordering::SeqCst);

        let [root, child] = digests_for([b"root", b"child"]);
        let manifest = vec![
            ManifestEntry {
                llcas_digest: root.clone(),
                blob: reapi::Digest { hash: "71".repeat(32), size_bytes: 4 },
                contents: Some(reapi::compress_frame(&reapi::encode_frame(&[], b"root"))),
            },
            // Not inlined, so this pass must go to the remote for it.
            ManifestEntry {
                llcas_digest: child.clone(),
                blob: reapi::Digest { hash: "72".repeat(32), size_bytes: 5 },
                contents: None,
            },
        ];
        register_instructions(state, &manifest);

        let outcome = proxy.materialize_manifest(&remote, state, &manifest, observed);

        assert!(outcome.is_err(), "precondition: the pass failed rather than skipping");
        assert!(
            state.withheld_roots.lock().unwrap().contains_key(&root),
            "the withhold must already be in place when the pass errors out"
        );
        assert!(
            !proxy
                .fetch_object(state, &dir.path(), "", &root)
                .expect("a declined fetch is an answer"),
            "so the demand load that follows still cannot put the root back"
        );
    }

    /// A digest is an interior node of one value graph and the ROOT of another
    /// whenever two actions share an output. Repairing the first root walks into
    /// the second, and producing that one unguarded stores it over its own hole,
    /// poisoning an association this fetch was never about.
    #[test]
    fn a_repair_does_not_produce_a_nested_withheld_root() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("withheld-root-nested");
        let state = path_state_for(&dir.path());
        let proxy = test_proxy();

        // outer owes inner; inner is itself a withheld root owing a node that
        // nothing can produce.
        let [outer, inner, unobtainable] = digests_for([b"outer", b"inner", b"missing"]);
        {
            let mut withheld = state.withheld_roots.lock().unwrap();
            withheld.insert(outer.clone(), vec![inner.clone()]);
            withheld.insert(inner.clone(), vec![unobtainable.clone()]);
        }
        // Both roots have usable inlined instructions, so only the guard stands
        // between them and the store.
        for (digest, payload) in [(&outer, b"outer".as_slice()), (&inner, b"inner".as_slice())] {
            state.pending_objects.lock().unwrap().insert(
                digest.clone(),
                PendingFetch {
                    blob: reapi::Digest { hash: "81".repeat(32), size_bytes: 4 },
                    contents: Some(reapi::compress_frame(&reapi::encode_frame(&[], payload))),
                },
            );
        }

        let produced = proxy
            .fetch_object(state, &dir.path(), "", &outer)
            .expect("a declined fetch is an answer");

        assert!(!produced, "the outer root is still owed a closure it cannot get");
        assert!(
            state.withheld_roots.lock().unwrap().contains_key(&inner),
            "and the nested root was NOT produced on the way: its own hole is \
             still open, so its own association must stay unbacked"
        );
        assert_eq!(
            state.stats_demand_fetched.load(Ordering::Relaxed),
            0,
            "nothing was stored at any level"
        );
    }

    /// The stack that breaks a cycle also bounds depth. Unproven withholds, so a
    /// record that points back at itself refuses rather than recursing.
    #[test]
    fn a_withheld_root_that_owes_itself_refuses_instead_of_recursing() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("withheld-root-cycle");
        let state = path_state_for(&dir.path());
        let proxy = test_proxy();

        let [root] = digests_for([b"node"]);
        state
            .withheld_roots
            .lock()
            .unwrap()
            .insert(root.clone(), vec![root.clone()]);
        state.pending_objects.lock().unwrap().insert(
            root.clone(),
            PendingFetch {
                blob: reapi::Digest { hash: "91".repeat(32), size_bytes: 4 },
                contents: Some(reapi::compress_frame(&reapi::encode_frame(&[], b"node"))),
            },
        );

        let produced = proxy
            .fetch_object(state, &dir.path(), "", &root)
            .expect("a declined fetch is an answer");

        assert!(!produced, "a closure that cannot be proven whole is withheld");
    }

    // A demand fetch is a door into the same store, and it does not have to come
    // after a resolve: the compiler asks for an object the moment it fails to
    // load one. If a wipe lands in between, this is the first thing to touch the
    // dead handle, and answering "present" from it tells the compiler an object
    // is there that its own live CAS has never seen.
    #[test]
    fn a_demand_fetch_arriving_first_after_a_wipe_does_not_answer_from_the_dead_store() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("wipe-fetch");
        let state = path_state_for(&dir.path());
        let digest = store_probe_object(state, b"present-before-the-wipe");
        let proxy = test_proxy();
        assert!(
            proxy
                .fetch_object(state, &dir.path(), "", &digest)
                .expect("fetch should not error"),
            "sanity: served from the live store before the wipe"
        );

        // No resolve in between: the wipe, then the fetch.
        dir.wipe();

        assert!(
            !proxy
                .fetch_object(state, &dir.path(), "", &digest)
                .expect("fetch should not error"),
            "a fetch after a wipe must not report an object the compiler's own CAS \
             cannot see: that is the `missing object` this rebind exists to prevent"
        );
        assert!(wait_until_serving(proxy, state), "the reopen finishes");
        assert!(!state.load_present(&digest), "on the live store");
    }

    // check_generation is the only caller that rebinds, and it must do so from
    // the wipe signal alone -- the marks it drops are worthless while the handle
    // they get re-learned through still points at the deleted store.
    #[test]
    fn a_wipe_rebinds_the_handle_and_drops_the_marks() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("wipe-guard");
        let state = path_state_for(&dir.path());
        let digest = store_probe_object(state, b"marked-local-before-the-wipe");
        state.shard(&digest).lock().unwrap().insert(digest.clone());
        let before = state.gen_counter.load(Ordering::SeqCst);

        dir.wipe();
        let proxy = test_proxy();
        assert!(!proxy.check_generation(state), "a wipe starts a reopen");
        assert!(wait_until_serving(proxy, state), "the reopen finishes");

        assert!(
            state.gen_counter.load(Ordering::SeqCst) > before,
            "a wipe must advance the generation so in-flight writes are dropped"
        );
        assert!(
            !state.shard(&digest).lock().unwrap().contains(&digest),
            "the known-local mark must be dropped"
        );
        assert!(
            !state.load_present(&digest),
            "and the probe behind it must now read the live store"
        );
    }

    // `tuist setup cache` can run while one Xcode is selected and the build with
    // another, whose plugin keeps its store in files the first one's cannot read.
    // The proxy here has a library it cannot even load, so only the building
    // Xcode's can serve the store.
    #[test]
    fn a_store_is_read_with_the_library_of_the_xcode_that_builds_in_it() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("building-xcode");
        let digest = unsafe {
            let options = crate::llcas_cas_options_create();
            let path = std::ffi::CString::new(dir.path()).unwrap();
            crate::llcas_cas_options_set_ondisk_path(options, path.as_ptr());
            let mut error = std::ptr::null_mut();
            let cas = crate::llcas_cas_create(options, &mut error);
            assert!(!cas.is_null(), "the compiler opens its store");
            let payload = b"compiled by the building Xcode";
            let data = llcas_data_t {
                data: payload.as_ptr() as *const std::ffi::c_void,
                size: payload.len(),
            };
            let mut id = llcas_objectid_t { opaque: 0 };
            assert!(!crate::llcas_cas_store_object(
                cas,
                data,
                std::ptr::null(),
                0,
                &mut id,
                &mut error
            ));
            let digest = crate::llcas_objectid_get_digest(cas, id);
            std::slice::from_raw_parts(digest.data, digest.size).to_vec()
        };
        let proxy = Proxy::new(
            "http://127.0.0.1:1".to_string(),
            crate::token::TokenProvider::from_env(),
            "/Applications/Xcode-setup.app/libToolchainCASPlugin.dylib".to_string(),
            None,
            None,
        );

        let state = opened_path_state(proxy, &dir.path());

        assert!(state.load_present(&digest), "the proxy sees what the compiler stored");
    }

    // A long-lived proxy outlives the Xcode a store was first built with. A build
    // recording the library already in use must not cost the store a reopen: every
    // compiler process records one.
    #[test]
    fn a_store_is_reopened_only_when_another_xcode_builds_in_it() {
        if run_in_cas_subprocess() {
            return;
        }
        let (dir, xcodes) = (TempCasDir::new("next-xcode"), TempCasDir::new("next-xcode-libraries"));
        let library = |name: &str| {
            let copy = xcodes.0.join(name);
            std::fs::copy(crate::upstream_path(), &copy).unwrap();
            copy.to_string_lossy().into_owned()
        };
        let (first, second) = (library("first.dylib"), library("second.dylib"));
        let opened_with = |state: &PathState| state.cas.read().unwrap().unwrap().up.path.clone();
        crate::upstream::record_library(&dir.0, &first);
        let proxy = test_proxy();
        let state = opened_path_state(proxy, &dir.path());
        let first_opened = opened_with(state);

        crate::upstream::record_library(&dir.0, &first);
        assert!(proxy.check_generation(state), "the same Xcode keeps the handle");

        crate::upstream::record_library(&dir.0, &second);
        assert!(!proxy.check_generation(state), "another Xcode starts a reopen");
        assert!(wait_until_serving(proxy, state));
        assert_ne!(opened_with(state), first_opened);

        std::fs::remove_file(&second).unwrap();
        crate::upstream::record_library(&dir.0, &xcodes.0.join("gone.dylib").to_string_lossy());
        assert!(!proxy.check_generation(state));
        assert!(wait_until_serving(proxy, state), "a library that is gone falls back to the proxy's own");
        assert_eq!(opened_with(state), crate::upstream_path());
    }

    // An open that does not return must not hold the resolves on its path. They
    // answer a miss, so the compiler compiles, where queueing behind the open
    // left every lookup waiting out the plugin's 120s socket timeout.
    #[test]
    fn a_blocked_reopen_does_not_park_resolves() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("reopen-blocked");
        let (entered_tx, entered_rx) = std::sync::mpsc::channel::<()>();
        let (release_tx, release_rx) = std::sync::mpsc::channel::<()>();
        let release_rx = Mutex::new(release_rx);
        let state = path_state_with_open(
            &dir.path(),
            Box::new(move |up: &'static Upstream, path: &str| {
                let _ = entered_tx.send(());
                let _ = release_rx.lock().unwrap().recv();
                unsafe { open_cas(up, path) }
            }),
        );
        let digest = store_probe_object(state, b"served-before-the-blocked-reopen");
        let key = b"reopen-blocked-key".to_vec();
        state
            .resolved
            .lock()
            .unwrap()
            .insert(key.clone(), Resolution::Hit(digest.clone()));
        let proxy = test_proxy();
        let remote = proxy.remote_for("tuist/reopen-blocked");
        let (answered_tx, answered_rx) = std::sync::mpsc::channel();
        type Answer = Result<Option<Vec<u8>>, String>;
        let spawn_resolve = |answered: std::sync::mpsc::Sender<Answer>| {
            let remote = remote.clone();
            let key = key.clone();
            std::thread::spawn(move || {
                let answer = proxy.resolve(&remote, "tuist/reopen-blocked", state, &key, None);
                let _ = answered.send(answer);
            });
        };

        dir.wipe();
        spawn_resolve(answered_tx.clone());
        entered_rx
            .recv_timeout(Duration::from_secs(10))
            .expect("the resolve that sees the wipe must start a reopen");
        const QUEUED: usize = 8;
        for _ in 0..QUEUED {
            spawn_resolve(answered_tx.clone());
        }
        drop(answered_tx);

        let deadline = Instant::now() + Duration::from_secs(5);
        let mut answers = Vec::new();
        while answers.len() < QUEUED + 1 {
            let Some(left) = deadline.checked_duration_since(Instant::now()) else {
                break;
            };
            let Ok(answer) = answered_rx.recv_timeout(left) else {
                break;
            };
            answers.push(answer);
        }
        let _ = release_tx.send(());

        assert_eq!(
            answers.len(),
            QUEUED + 1,
            "every resolve must answer while the reopen is blocked, not wait for it"
        );
        assert!(
            answers.iter().all(|answer| matches!(answer, Ok(None))),
            "a store being reopened answers misses: {answers:?}"
        );
        assert_eq!(
            state.stats_reopen_misses.load(Ordering::Relaxed),
            (QUEUED + 1) as u64
        );
        assert!(
            wait_until_serving(proxy, state),
            "the path serves again once the open returns"
        );
        assert!(
            !state.load_present(&digest),
            "and it serves the live store, not the deleted one"
        );
    }

    // A failed open leaves the path with no store to answer from. Retrying it
    // inside every resolve queues each resolve behind the previous attempt, and
    // serving from the handle it could not replace answers about the deleted
    // store.
    #[test]
    fn a_failed_reopen_answers_misses_without_retrying_per_resolve() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("reopen-failing");
        let attempts = Arc::new(AtomicU64::new(0));
        let counted = attempts.clone();
        let state = path_state_with_open(
            &dir.path(),
            Box::new(move |_: &'static Upstream, _: &str| {
                counted.fetch_add(1, Ordering::SeqCst);
                Err("injected open failure".to_string())
            }),
        );
        let digest = store_probe_object(state, b"served-before-the-failed-reopen");
        let key = b"reopen-failing-key".to_vec();
        state
            .resolved
            .lock()
            .unwrap()
            .insert(key.clone(), Resolution::Hit(digest));
        let proxy = test_proxy();
        let remote = proxy.remote_for("tuist/reopen-failing");

        dir.wipe();
        let mut answers = Vec::new();
        for _ in 0..20 {
            answers.push(proxy.resolve(&remote, "tuist/reopen-failing", state, &key, None));
            std::thread::sleep(Duration::from_millis(5));
        }
        let deadline = Instant::now() + Duration::from_secs(5);
        while attempts.load(Ordering::SeqCst) == 0 && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(5));
        }

        let served = answers
            .iter()
            .filter(|answer| !matches!(answer, Ok(None)))
            .count();
        assert_eq!(served, 0, "a store that could not be reopened answers misses");
        assert_eq!(
            attempts.load(Ordering::SeqCst),
            1,
            "a failed reopen is retried on an interval, not by every resolve"
        );
    }

    // By the time the fresh handle is opened, the stale one is out of the slot
    // and the generation has advanced, so nothing probed through the stale
    // handle can be committed once the fresh one serves.
    #[test]
    fn a_reopen_releases_the_stale_handle_before_opening() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("reopen-order");
        let this: Arc<std::sync::OnceLock<&'static PathState>> = Arc::default();
        let seen: Arc<Mutex<Vec<(bool, u64)>>> = Arc::default();
        let (this_in_open, seen_in_open) = (this.clone(), seen.clone());
        let state = path_state_with_open(
            &dir.path(),
            Box::new(move |up: &'static Upstream, path: &str| {
                if let Some(state) = this_in_open.get() {
                    let slot = state.cas.try_read();
                    let released = matches!(slot.as_deref(), Ok(None));
                    drop(slot);
                    let generation = state.gen_counter.load(Ordering::SeqCst);
                    seen_in_open.lock().unwrap().push((released, generation));
                }
                unsafe { open_cas(up, path) }
            }),
        );
        let _ = this.set(state);
        let before = state.gen_counter.load(Ordering::SeqCst);

        dir.wipe();
        state.reopen_cas().unwrap();

        let seen = seen.lock().unwrap().clone();
        assert_eq!(seen.len(), 1, "one reopen, one open");
        assert!(seen[0].0, "the stale handle must be released before the fresh open");
        assert!(
            seen[0].1 > before,
            "the generation must advance before the fresh open"
        );
    }

    // Records a project does not upload are removed by the spool cleaner.
    fn wait_until_gone(path: &Path) -> bool {
        let deadline = Instant::now() + Duration::from_secs(10);
        while path.exists() {
            if Instant::now() >= deadline {
                return false;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        true
    }

    // `path_state` registers a store without opening it; the open runs on a
    // `cas-reopen` thread.
    fn opened_path_state(proxy: &Proxy, path: &str) -> &'static PathState {
        let state = proxy.path_state(path).unwrap();
        assert!(wait_until_serving(proxy, state), "the store opens");
        state
    }

    // `check_generation` hands a reopen to its own thread and answers `false`
    // until that thread finishes.
    fn wait_until_serving(proxy: &Proxy, state: &'static PathState) -> bool {
        let deadline = Instant::now() + Duration::from_secs(10);
        while Instant::now() < deadline {
            if proxy.check_generation(state) {
                return true;
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        false
    }

    #[test]
    fn a_path_answers_misses_while_its_store_is_reopened_or_failed() {
        let now = Instant::now();
        let (g1, g2) = (generation(1, 100), generation(2, 200));
        let bound = |reopen: Reopen| StoreBinding {
            generation: Some(g1),
            reopen,
            open_started: None,
        };
        let in_flight = Reopen::InFlight;
        let failed = Reopen::Failed { at: now };
        let retry_due = now + REOPEN_RETRY_INTERVAL;

        assert_eq!(store_verdict(&bound(Reopen::Idle), Some(g1), now), StoreVerdict::Serve);
        assert_eq!(
            store_verdict(&bound(Reopen::Idle), Some(g2), now),
            StoreVerdict::Reopen(g2)
        );
        assert_eq!(
            store_verdict(&bound(Reopen::Idle), None, now),
            StoreVerdict::Serve,
            "a gone directory is left to reclaim_idle"
        );
        assert_eq!(
            store_verdict(&bound(in_flight), Some(g2), retry_due),
            StoreVerdict::Unavailable
        );
        assert_eq!(
            store_verdict(&bound(failed), Some(g2), now),
            StoreVerdict::Unavailable
        );
        assert_eq!(
            store_verdict(&bound(failed), Some(g1), retry_due),
            StoreVerdict::Reopen(g1),
            "a failed reopen left the slot empty, so it is retried without a further wipe"
        );
        assert_eq!(
            store_verdict(&bound(failed), None, retry_due),
            StoreVerdict::Unavailable
        );
        assert_eq!(
            store_verdict(&bound(Reopen::Released), Some(g1), now),
            StoreVerdict::Reopen(g1),
            "a released store reopens on its first use"
        );
        assert_eq!(
            store_verdict(&bound(Reopen::Released), None, now),
            StoreVerdict::Unavailable,
            "and never while its directory is gone, which the open would create"
        );
    }

    // Once `REOPEN_RETRY_INTERVAL` has passed, the next check retries a failed
    // reopen, and a retry that opens puts the path back in service on the live
    // store.
    #[test]
    fn a_failed_reopen_is_retried_after_the_interval() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("reopen-retry");
        let attempts = Arc::new(AtomicU64::new(0));
        let counted = attempts.clone();
        let state = path_state_with_open(
            &dir.path(),
            Box::new(move |up: &'static Upstream, path: &str| {
                if counted.fetch_add(1, Ordering::SeqCst) == 0 {
                    return Err("injected open failure".to_string());
                }
                unsafe { open_cas(up, path) }
            }),
        );
        let digest = store_probe_object(state, b"present-before-the-retried-reopen");
        let proxy = test_proxy();

        dir.wipe();
        assert!(!proxy.check_generation(state), "the wipe starts a reopen");
        let deadline = Instant::now() + Duration::from_secs(10);
        let failed_at = loop {
            let reopen = state.binding.lock().unwrap().reopen;
            if let Reopen::Failed { at } = reopen {
                break at;
            }
            assert!(Instant::now() < deadline, "the injected failure is recorded");
            std::thread::sleep(Duration::from_millis(2));
        };
        assert!(!proxy.check_generation(state), "inside the interval nothing retries");
        assert_eq!(attempts.load(Ordering::SeqCst), 1);

        state.binding.lock().unwrap().reopen = Reopen::Failed {
            at: failed_at.checked_sub(REOPEN_RETRY_INTERVAL).unwrap(),
        };
        assert!(wait_until_serving(proxy, state), "the retry opens the store");
        assert_eq!(attempts.load(Ordering::SeqCst), 2);
        assert!(
            !state.load_present(&digest),
            "and the path serves the live store"
        );
    }

    fn upstream_registry_proxy(registry: &Path) -> &'static Proxy {
        Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            crate::upstream_path(),
            Some(registry.to_path_buf()),
            None,
        )
    }

    // Every handle on a store holds its lock file shared, so an exclusive lock
    // is granted only once none is left.
    fn store_is_unheld(store: &str) -> bool {
        let lock = std::fs::File::options()
            .write(true)
            .open(Path::new(store).join("lock"))
            .unwrap();
        lock.try_lock().is_ok()
    }

    fn wait_until_released(state: &'static PathState) -> bool {
        let deadline = Instant::now() + Duration::from_secs(10);
        while Instant::now() < deadline {
            let in_flight = matches!(state.binding.lock().unwrap().reopen, Reopen::InFlight);
            if !in_flight && state.cas.read().unwrap().is_none() {
                return true;
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        false
    }

    fn empty_snapshot() -> Arc<Snapshot> {
        Arc::new(Snapshot {
            nodes: Vec::new(),
            node_index: HashMap::new(),
            keys: HashMap::new(),
            key_order: Vec::new(),
            watermark: 0,
        })
    }

    // The upstream store keeps every standalone leaf it has loaded mapped until
    // its handle is disposed, and each mapping pins a vnode. A handle kept for
    // the proxy's lifetime therefore holds a vnode for every leaf any build ever
    // loaded through it.
    #[test]
    fn an_idle_store_releases_its_handle_and_reopens_on_next_use() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("release-idle");
        let store = store_in(&dir, "store");
        let proxy = upstream_registry_proxy(&dir.0.join("registry"));
        let state = opened_path_state(proxy, &store);
        let digest = store_probe_object(state, b"present-before-the-release");
        assert!(!store_is_unheld(&store), "sanity: the proxy holds the store");

        proxy.reclaim_idle_at(IDLE_RECLAIM + Duration::from_secs(1));

        assert!(wait_until_released(state), "an idle store's handle is disposed");
        assert!(store_is_unheld(&store), "and nothing of the proxy holds the store");
        assert!(
            !proxy.check_generation(state),
            "the next use starts a reopen instead of waiting for it"
        );
        assert!(wait_until_serving(proxy, state), "the reopen finishes");
        assert!(state.load_present(&digest), "on the same store");
    }

    // The sweep publishes a spooled record by reading its graph from the store.
    #[test]
    fn an_idle_store_whose_spool_owes_publications_keeps_its_handle() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("release-spooled");
        let store = store_in(&dir, "store");
        let proxy = upstream_registry_proxy(&dir.0.join("registry"));
        let state = opened_path_state(proxy, &store);
        std::fs::create_dir_all(spool_dir(&store)).unwrap();
        std::fs::write(spool_dir(&store).join("record"), b"record").unwrap();

        proxy.reclaim_idle_at(IDLE_RECLAIM + Duration::from_secs(1));

        assert_eq!(state.binding.lock().unwrap().reopen, Reopen::Idle);
        assert!(state.cas.read().unwrap().is_some());
    }

    #[test]
    fn a_forgotten_store_releases_its_handle() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("release-forgotten");
        let registry = dir.0.join("registry");
        let store = store_in(&dir, "store");
        std::fs::write(&registry, format!("{store}\ttuist/app\n")).unwrap();
        let unused = format!("{store}\t{}\n", a_day_past_the_forget_window());
        std::fs::write(uses_path_for(&registry), unused).unwrap();
        let proxy = upstream_registry_proxy(&registry);
        let state = opened_path_state(proxy, &store);

        proxy.forget_unused_paths();

        assert!(wait_until_released(state), "a forgotten store's handle is disposed");
        assert!(store_is_unheld(&store));
    }

    // Opening a store creates its directory, so any open of a deleted store
    // brings it back and refills it.
    #[test]
    fn a_deleted_store_releases_its_handle_and_is_never_recreated() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("release-deleted");
        let registry = dir.0.join("registry");
        let store = store_in(&dir, "store");
        std::fs::write(&registry, format!("{store}\ttuist/app\n")).unwrap();
        let proxy = upstream_registry_proxy(&registry);
        let state = opened_path_state(proxy, &store);
        store_probe_object(state, b"present-before-the-delete");

        std::fs::remove_dir_all(&store).unwrap();
        proxy.reclaim_idle_at(Duration::ZERO);

        assert!(wait_until_released(state), "a deleted store's handle is disposed");
        let remote = proxy.remote_for("tuist/app");
        assert_eq!(
            proxy.resolve(&remote, "tuist/app", state, b"deleted-store-key", None),
            Ok(None)
        );
        assert!(!proxy.check_generation(state));
        proxy.prematerialize_snapshot("tuist/app", &empty_snapshot());
        std::thread::sleep(Duration::from_millis(100));
        assert!(!Path::new(&store).exists(), "a store the user deleted stays deleted");
    }

    #[test]
    fn a_warm_does_not_recreate_a_registered_store_that_was_deleted() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("warm-deleted");
        let registry = dir.0.join("registry");
        let store = store_in(&dir, "store");
        std::fs::write(&registry, format!("{store}\ttuist/app\n")).unwrap();
        let proxy = upstream_registry_proxy(&registry);
        std::fs::remove_dir_all(&store).unwrap();

        proxy.prematerialize_snapshot("tuist/app", &empty_snapshot());

        assert!(!Path::new(&store).exists(), "a store the user deleted stays deleted");
        assert!(proxy.path_state(&store).is_err());
        assert!(!Path::new(&store).exists());
    }

    // An instance's stores are the DerivedData of each checkout that built it.
    // Warming every one of them multiplied the downloads and the disk writes by
    // their number, and left every store open and mapped.
    #[test]
    fn a_warm_opens_only_the_store_its_instance_used_last() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("warm-active");
        let registry = dir.0.join("registry");
        let older = store_in(&dir, "older");
        let latest = store_in(&dir, "latest");
        let oldest = store_in(&dir, "oldest");
        let other = store_in(&dir, "other");
        std::fs::write(
            &registry,
            format!("{older}\ttuist/app\n{latest}\ttuist/app\n{oldest}\ttuist/app\n{other}\ttuist/other\n"),
        )
        .unwrap();
        let now = unix_seconds();
        std::fs::write(
            uses_path_for(&registry),
            format!(
                "{older}\t{}\n{latest}\t{}\n{oldest}\t{}\n{other}\t{now}\n",
                now - 2 * 60 * 60,
                now - 60 * 60,
                now - 3 * 60 * 60
            ),
        )
        .unwrap();
        let proxy = upstream_registry_proxy(&registry);

        proxy.prematerialize_snapshot("tuist/app", &empty_snapshot());

        let opened: BTreeSet<String> = proxy.paths.lock().unwrap().keys().cloned().collect();
        assert_eq!(opened, BTreeSet::from([latest]));
    }

    // The store a build is about to use is the one the warm is for, and a
    // machine left alone overnight has released it.
    #[test]
    fn a_warm_reopens_a_released_store_and_runs_on_it() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("warm-released");
        let registry = dir.0.join("registry");
        let store = store_in(&dir, "store");
        std::fs::write(&registry, format!("{store}\ttuist/app\n")).unwrap();
        let proxy = upstream_registry_proxy(&registry);
        let state = opened_path_state(proxy, &store);
        let node = store_probe_object(state, b"warm-node");
        proxy.reclaim_idle_at(IDLE_RECLAIM + Duration::from_secs(1));
        assert!(wait_until_released(state));
        let snapshot = Snapshot {
            nodes: vec![(
                node.clone(),
                reapi::Digest {
                    hash: "0".repeat(64),
                    size_bytes: 1,
                },
            )],
            node_index: HashMap::from([(node, 0)]),
            keys: HashMap::from([([7u8; 32], vec![0])]),
            key_order: vec![[7u8; 32]],
            watermark: 0,
        };

        proxy.prematerialize_snapshot("tuist/app", &Arc::new(snapshot));

        let deadline = Instant::now() + Duration::from_secs(10);
        while !(state.cas.read().unwrap().is_some() && proxy.materialize_jobs.lock().unwrap().is_empty()) {
            assert!(Instant::now() < deadline, "the warm reopens the store and drains");
            std::thread::sleep(Duration::from_millis(2));
        }
    }

    // A record left spooled under a store the proxy has not opened since it
    // started (a shed or failed upload, a restart mid-drain) is owed all the
    // same, and its path is not forgotten while it is.
    #[test]
    fn the_sweep_reaches_the_spool_of_a_registered_store_the_proxy_has_not_opened() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("sweep-unopened");
        let registry = dir.0.join("registry");
        let older = store_in(&dir, "older");
        let latest = store_in(&dir, "latest");
        std::fs::write(&registry, format!("{older}\ttuist/app\n{latest}\ttuist/app\n")).unwrap();
        let now = unix_seconds();
        std::fs::write(
            uses_path_for(&registry),
            format!("{older}\t{}\n{latest}\t{now}\n", now - 60 * 60),
        )
        .unwrap();
        // Not uploading, so reaching the record deletes it.
        std::fs::write(sources_path_for(&registry), r#"{"tuist/app":{"upload":false}}"#).unwrap();
        std::fs::create_dir_all(spool_dir(&older)).unwrap();
        let record = spool_dir(&older).join("record");
        std::fs::write(&record, b"record").unwrap();
        let proxy = upstream_registry_proxy(&registry);
        proxy.prematerialize_snapshot("tuist/app", &empty_snapshot());

        proxy.sweep();

        assert!(wait_until_gone(&record), "the spooled record is reached");
        assert!(
            !proxy.paths.lock().unwrap().contains_key(&older),
            "without opening a store it did not need"
        );
    }

    /// A registry proxy over one uploading store holding `records`, each spooled
    /// `age` ago, whose publisher hands each record path to `publish` in place
    /// of a publication.
    fn spool_fixture<F>(
        name: &str,
        records: &[(&str, Duration)],
        publish: F,
    ) -> (TempCasDir, String, &'static Proxy)
    where
        F: Fn(&str) + Send + Sync + 'static,
    {
        let dir = TempCasDir::new(name);
        let registry = dir.0.join("registry");
        let store = store_in(&dir, "store");
        std::fs::write(&registry, format!("{store}\ttuist/app\n")).unwrap();
        std::fs::write(uses_path_for(&registry), format!("{store}\t{}\n", unix_seconds())).unwrap();
        std::fs::write(
            sources_path_for(&registry),
            r#"{"tuist/app":{"trunk":"main","upload":true}}"#,
        )
        .unwrap();
        std::fs::create_dir_all(spool_dir(&store)).unwrap();
        for (record, age) in records {
            let path = spool_dir(&store).join(record);
            std::fs::write(&path, b"record").unwrap();
            std::fs::OpenOptions::new()
                .write(true)
                .open(&path)
                .unwrap()
                .set_modified(std::time::SystemTime::now() - *age)
                .unwrap();
        }
        let proxy = upstream_registry_proxy(&registry);
        proxy.publisher.configure(1, move |item| {
            let Some((_, rest)) = take_u16_field(&item) else { return };
            let Some((_, rest)) = take_u16_field(rest) else { return };
            let Some((_, rest)) = take_u16_field(rest) else { return };
            let Some((_, record_path)) = take_u16_field(rest) else { return };
            publish(&String::from_utf8_lossy(record_path));
        });
        (dir, store, proxy)
    }

    fn published_records() -> (Arc<Mutex<Vec<String>>>, impl Fn(&str) + Send + Sync + 'static) {
        let published = Arc::new(Mutex::new(Vec::new()));
        let recorded = published.clone();
        (published, move |record_path: &str| {
            let name = Path::new(record_path).file_name().unwrap().to_string_lossy();
            recorded.lock().unwrap().push(name.into_owned());
        })
    }

    // The breaker stops a refused credential's requests, not the reads in front
    // of them: every record and its tags were read on every tick before the
    // publication saw the refusal, ~2 cores on a machine with ~293k records.
    #[test]
    fn the_sweep_reads_no_record_while_the_remote_refuses_publications() {
        let (published, publish) = published_records();
        let (_dir, store, proxy) =
            spool_fixture("sweep-refused", &[("1234-0", Duration::ZERO)], publish);
        proxy.remote_for("tuist/app").refuse_publications_at(reapi::now_ms());

        proxy.sweep();
        assert!(proxy.publisher.wait_idle(Duration::from_secs(10)));

        assert!(published.lock().unwrap().is_empty());
        assert!(spool_dir(&store).join("1234-0").exists(), "and the record is kept");
    }

    // Once the refusal's window runs out, one publication probes it. The
    // breaker closes on any answer but another refusal, and the next tick
    // enqueues the rest.
    #[test]
    fn a_refusal_whose_window_ran_out_is_probed_by_the_newest_record_alone() {
        let (published, publish) = published_records();
        let (_dir, _store, proxy) = spool_fixture(
            "sweep-probe",
            &[
                ("1234-0", Duration::from_secs(30 * 60)),
                ("1234-1", Duration::from_secs(10 * 60)),
                ("1234-2", Duration::from_secs(20 * 60)),
            ],
            publish,
        );
        let remote = proxy.remote_for("tuist/app");
        remote.refuse_publications_at(reapi::now_ms() - 10 * 60 * 1000);
        assert_eq!(remote.publication_gate(), reapi::PublicationGate::ProbeDue);

        proxy.sweep();
        assert!(proxy.publisher.wait_idle(Duration::from_secs(10)));

        assert_eq!(*published.lock().unwrap(), vec!["1234-1".to_string()]);
    }

    // An hour-old record is a publication that failed every retry. The
    // periodic sweep drops it instead of reading it on every tick forever.
    #[test]
    fn the_sweep_drops_a_record_older_than_the_age_cap() {
        let (published, publish) = published_records();
        let (_dir, store, proxy) = spool_fixture(
            "sweep-age-cap",
            &[
                ("1234-0", SPOOL_RECORD_MAX_AGE + Duration::from_secs(60)),
                ("1234-1", Duration::ZERO),
            ],
            publish,
        );
        let tags = spool_dir(&store).join(format!("1234-0{TAGS_SUFFIX}"));
        std::fs::write(&tags, b"main\nmain").unwrap();

        proxy.sweep();
        assert!(proxy.publisher.wait_idle(Duration::from_secs(10)));

        assert!(!spool_dir(&store).join("1234-0").exists(), "the record is dropped");
        assert!(!tags.exists(), "with its tags");
        assert_eq!(
            *published.lock().unwrap(),
            vec!["1234-1".to_string()],
            "and never published, unlike a recent one"
        );
    }

    // A drain is a runner's teardown, and its promote gate reads an empty spool
    // as "everything landed": it publishes even a record past the age cap.
    #[test]
    fn a_drain_never_drops_a_record_for_its_age() {
        let (dir, registry) = drain_fixture("age-cap");
        let record = dir.join("cas").join("tuist-spool").join("1234-0");
        std::fs::write(&record, b"old").expect("record");
        std::fs::OpenOptions::new()
            .write(true)
            .open(&record)
            .unwrap()
            .set_modified(std::time::SystemTime::now() - SPOOL_RECORD_MAX_AGE * 2)
            .unwrap();
        let attempts = Arc::new(AtomicU64::new(0));
        let counted = attempts.clone();
        let proxy = proxy_with_publisher(registry, move |_| {
            counted.fetch_add(1, Ordering::SeqCst);
        });

        let remaining = proxy.drain_publications(
            &dir.join("cas").to_string_lossy(),
            Some("tuist/mastodon"),
            Duration::from_millis(500),
        );

        assert_eq!(remaining, 1, "the record is still owed");
        assert!(attempts.load(Ordering::SeqCst) >= 1, "and was published, not dropped");
        std::fs::remove_dir_all(&dir).ok();
    }

    // A warm stamps no use, so a store that went idle before its warm started
    // is idle for the whole of it. Its running jobs write through the handle.
    #[test]
    fn an_idle_store_keeps_its_handle_while_a_materialization_runs() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("release-materializing");
        let store = store_in(&dir, "store");
        // Accepts the connection and never answers, so the job's blob read
        // stays in flight for the rest of the test.
        let silent = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let proxy = Proxy::new(
            format!("http://{}", silent.local_addr().unwrap()),
            crate::token::TokenProvider::from_env(),
            crate::upstream_path(),
            Some(dir.0.join("registry")),
            None,
        );
        let state = opened_path_state(proxy, &store);
        let [absent] = digests_for([b"materialized-while-idle"]);
        let remote = proxy.remote_for("tuist/app");
        let manifest = vec![ManifestEntry {
            llcas_digest: absent,
            blob: reapi::Digest {
                hash: "0".repeat(64),
                size_bytes: 1,
            },
            contents: None,
        }];

        proxy.enqueue_materialize(state, &remote, manifest, state.gen_counter.load(Ordering::SeqCst));
        let _connection = silent.accept().expect("the job reads its blob");
        proxy.reclaim_idle_at(IDLE_RECLAIM + Duration::from_secs(1));

        assert_eq!(state.binding.lock().unwrap().reopen, Reopen::Idle);
        std::thread::sleep(Duration::from_millis(100));
        assert!(!store_is_unheld(&store), "the running job's store stays open");
    }

    // Pruning with no handle of ours on the store is what rotates it best, so
    // there is no reason to open one.
    #[test]
    fn a_prune_of_a_released_store_leaves_it_released() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("prune-released");
        let store = store_in(&dir, "store");
        let proxy = upstream_registry_proxy(&dir.0.join("registry"));
        let state = opened_path_state(proxy, &store);
        proxy.reclaim_idle_at(IDLE_RECLAIM + Duration::from_secs(1));
        assert!(wait_until_released(state));

        proxy
            .prune_ondisk(&store, 1024 * 1024)
            .expect("the proxy knows the path")
            .expect("the prune runs");

        assert_eq!(state.binding.lock().unwrap().reopen, Reopen::Released);
        assert!(store_is_unheld(&store));
    }

    // A path is registered before its store opens, and the open runs on a
    // thread of its own. One that does not return must not hold the requests on
    // its path, open the store again, or go unreported.
    #[test]
    fn a_blocked_first_open_does_not_park_requests_and_is_reported_once() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("first-open-blocked");
        let store = store_in(&dir, "store");
        let proxy = upstream_registry_proxy(&dir.0.join("registry"));
        proxy.stalls.report_after_ms.store(300, Ordering::Relaxed);
        let opens = Arc::new(AtomicU64::new(0));
        let (entered_tx, entered_rx) = std::sync::mpsc::channel::<()>();
        let (release_tx, release_rx) = std::sync::mpsc::channel::<()>();
        let blocking_open = {
            let opens = opens.clone();
            let release_rx = Mutex::new(release_rx);
            move || -> OpenCas {
                Box::new(move |up: &'static Upstream, path: &str| {
                    opens.fetch_add(1, Ordering::SeqCst);
                    let _ = entered_tx.send(());
                    let _ = release_rx.lock().unwrap().recv();
                    unsafe { open_cas(up, path) }
                })
            }
        };
        let state = proxy
            .path_state_opening_with(&store, blocking_open)
            .expect("registering does not wait for the open");
        entered_rx
            .recv_timeout(Duration::from_secs(10))
            .expect("registration starts the open");

        let remote = proxy.remote_for("tuist/app");
        let (answered_tx, answered_rx) = std::sync::mpsc::channel();
        const REQUESTS: usize = 8;
        for index in 0..REQUESTS {
            let (remote, answered) = (remote.clone(), answered_tx.clone());
            let store = store.clone();
            std::thread::spawn(move || {
                let state = proxy.path_state(&store).expect("the path is registered");
                let key = format!("first-open-blocked-{index}");
                let resolved = proxy.resolve(&remote, "tuist/app", state, key.as_bytes(), None);
                let fetched = proxy.fetch_object(state, &store, "tuist/app", key.as_bytes());
                let _ = answered.send((resolved, fetched));
            });
        }
        drop(answered_tx);
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut answers = Vec::new();
        while answers.len() < REQUESTS {
            let Some(left) = deadline.checked_duration_since(Instant::now()) else {
                break;
            };
            let Ok(answer) = answered_rx.recv_timeout(left) else {
                break;
            };
            answers.push(answer);
        }
        assert_eq!(
            answers.len(),
            REQUESTS,
            "every request answers while the open is blocked, not after it"
        );
        assert!(
            answers
                .iter()
                .all(|(resolved, fetched)| matches!(resolved, Ok(None)) && matches!(fetched, Ok(false))),
            "a store being opened answers misses: {answers:?}"
        );

        std::thread::sleep(Duration::from_millis(350));
        let socket = dir.0.join("proxy.sock");
        let listener = UnixListener::bind(&socket).unwrap();
        std::thread::spawn(move || proxy.serve(listener));
        let client = crate::proxy_proto::ProxyClient {
            socket_path: socket.to_string_lossy().into_owned(),
        };
        let stalled = client
            .resolve(&store, "tuist/app", b"first-open-stalled")
            .err()
            .expect("a lookup on a store whose open is stuck names it");
        assert!(stalled.contains(STORE_STALL_ERROR), "{stalled}");
        assert!(stalled.contains(&format!("opening the store at {store}")), "{stalled}");
        let reported = proxy.stalls.take_stalls(Instant::now());
        assert_eq!(reported.len(), 1, "{reported:?}");
        assert_eq!((reported[0].0.as_str(), reported[0].1), (store.as_str(), "opening the store"));
        assert!(
            proxy.stalls.take_stalls(Instant::now()).is_empty(),
            "a stuck open is reported once, not per check"
        );

        release_tx.send(()).unwrap();
        assert!(wait_until_serving(proxy, state), "the path serves once the open returns");
        assert_eq!(opens.load(Ordering::SeqCst), 1, "no request opened the store again");
        assert!(proxy.stalls.stalled_on(&store, Instant::now()).is_none());
        let digest = store_probe_object(state, b"served-after-the-blocked-open");
        state
            .resolved
            .lock()
            .unwrap()
            .insert(b"first-open-served".to_vec(), Resolution::Hit(digest.clone()));
        match client.resolve(&store, "tuist/app", b"first-open-served") {
            Ok(crate::proxy_proto::Resolution::Hit(value)) => assert_eq!(value, digest),
            Ok(crate::proxy_proto::Resolution::Miss) => panic!("the opened store serves hits"),
            Err(error) => panic!("the opened store serves hits: {error}"),
        }
    }

    // The build system's concurrent key queries are the first requests on a
    // store they create, so they all arrive inside its first open.
    #[test]
    fn a_resolve_during_a_prompt_first_open_is_served_from_the_store() {
        if run_in_cas_subprocess() {
            return;
        }
        let dir = TempCasDir::new("first-open-prompt");
        let store = store_in(&dir, "store");
        let proxy = upstream_registry_proxy(&dir.0.join("registry"));
        let slow_open = || -> OpenCas {
            Box::new(|up: &'static Upstream, path: &str| {
                std::thread::sleep(Duration::from_millis(150));
                unsafe { open_cas(up, path) }
            })
        };
        let state = proxy
            .path_state_opening_with(&store, slow_open)
            .expect("registering does not wait for the open");
        let key = b"first-open-prompt";
        state
            .resolved
            .lock()
            .unwrap()
            .insert(key.to_vec(), Resolution::Miss(Instant::now()));

        let remote = proxy.remote_for("tuist/app");
        let resolved = proxy.resolve(&remote, "tuist/app", state, key, None);

        assert!(matches!(resolved, Ok(None)), "{resolved:?}");
        assert_eq!(
            state.stats_reopen_misses.load(Ordering::Relaxed),
            0,
            "an open that finishes within moments is waited for, not answered as a miss"
        );
    }

    #[test]
    fn store_work_past_the_threshold_is_reported_once_and_forgotten_when_it_returns() {
        let stalls = StoreStalls::new();
        let work = stalls.begin("/dd/plugin", "writing a publication's tags");
        let past = Instant::now() + STORE_STALL_REPORT;

        assert!(stalls.take_stalls(Instant::now()).is_empty(), "not stuck yet");
        assert!(stalls.stalled_on("/dd/plugin", Instant::now()).is_none());

        let reported = stalls.take_stalls(past);
        assert_eq!(reported.len(), 1);
        assert_eq!(reported[0].0, "/dd/plugin");
        assert_eq!(reported[0].1, "writing a publication's tags");
        assert!(stalls.take_stalls(past).is_empty(), "reported once");
        assert_eq!(
            stalls.stalled_on("/dd/plugin", past).map(|(what, _)| what),
            Some("writing a publication's tags"),
            "and still named to lookups until it returns"
        );
        assert!(stalls.stalled_on("/dd/other", past).is_none());

        drop(work);
        assert!(stalls.stalled_on("/dd/plugin", past).is_none());
    }

    // The tags sidecar and the removal of a record the project does not upload
    // are file operations in the store's directory, where one can block
    // indefinitely. The request that hands a record over is answered without
    // them: the publisher writes the tags and the spool cleaner removes records.
    #[test]
    fn a_publish_is_answered_while_the_spool_work_behind_it_is_blocked() {
        let dir = std::env::temp_dir().join(format!("tuist-publish-blocked-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        let spool = dir.join("cas").join("tuist-spool");
        std::fs::create_dir_all(&spool).expect("spool");
        let registry = dir.join("registry");
        std::fs::write(
            sources_path_for(&registry),
            r#"{"tuist/uploads":{"trunk":"main"},"tuist/read-only":{"upload":false}}"#,
        )
        .expect("sources");
        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            String::new(),
            Some(registry),
            None,
        );
        let (release, released) = std::sync::mpsc::channel::<()>();
        let released = Arc::new(Mutex::new(released));
        let blocked = released.clone();
        proxy.publisher.configure(1, move |_| {
            let _ = blocked.lock().unwrap().recv_timeout(Duration::from_secs(10));
        });
        let blocked = released.clone();
        proxy.spool_cleaner.configure(1, move |item| {
            let _ = blocked.lock().unwrap().recv_timeout(Duration::from_secs(10));
            remove_record(&String::from_utf8_lossy(&item));
        });
        let socket = dir.join("proxy.sock");
        let listener = UnixListener::bind(&socket).expect("bind");
        std::thread::spawn(move || proxy.serve(listener));
        let client = crate::proxy_proto::ProxyClient {
            socket_path: socket.to_string_lossy().into_owned(),
        };
        let cas_path = dir.join("cas").to_string_lossy().into_owned();

        for (instance, name) in [("tuist/uploads", "1234-0"), ("tuist/read-only", "1234-1")] {
            let record = spool.join(name);
            std::fs::write(&record, b"record").expect("record");
            let started = Instant::now();
            client
                .publish(&cas_path, instance, &record.to_string_lossy())
                .expect("the proxy answers");
            assert!(
                started.elapsed() < Duration::from_secs(1),
                "{instance}: the answer does not wait for the spool work"
            );
        }
        assert!(!spool.join("1234-0.tags").exists(), "the request wrote no tags");
        assert!(spool.join("1234-1").exists(), "nor removed the record itself");

        release.send(()).unwrap();
        release.send(()).unwrap();
        assert!(
            wait_until_gone(&spool.join("1234-1")),
            "the spool cleaner removes the record a project does not upload"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    // The publisher binds a record's tags when it first handles it, and a copy
    // queued twice can reach it after the first copy was published. A sidecar
    // written for a record that is gone would be read back by the next record
    // that reuses its name.
    #[test]
    fn a_publication_of_a_record_already_gone_writes_no_tags() {
        let dir = std::env::temp_dir().join(format!("tuist-gone-record-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        let spool = dir.join("cas").join("tuist-spool");
        std::fs::create_dir_all(&spool).expect("spool");
        let proxy = test_proxy();
        let cas_path = dir.join("cas").to_string_lossy().into_owned();
        let record = spool.join("1234-0").to_string_lossy().into_owned();
        let item = proxy
            .publish_item_bytes(&cas_path, "tuist/app", &record)
            .expect("an uploading project");

        proxy.publish_item(&item);

        assert!(!Path::new(&tags_path(&record)).exists());
        std::fs::remove_dir_all(&dir).ok();
    }

    type Captured = Arc<Mutex<Vec<(String, String)>>>;

    /// A proxy over `registry` whose publisher, instead of publishing, captures
    /// each item's (branch, record path).
    fn capturing_proxy(registry: PathBuf) -> (&'static Proxy, Captured) {
        let proxy = Proxy::new(
            "http://127.0.0.1:1".into(),
            crate::token::TokenProvider::from_env(),
            String::new(),
            Some(registry),
            None,
        );
        let captured: Captured = Arc::default();
        let sink = captured.clone();
        proxy.publisher.configure(1, move |item| {
            let (_, rest) = take_u16_field(&item).expect("instance");
            let (_, rest) = take_u16_field(rest).expect("cas path");
            let (branch, rest) = take_u16_field(rest).expect("branch");
            let (_, record) = take_u16_field(rest).expect("trunk");
            sink.lock().unwrap().push((
                String::from_utf8_lossy(branch).into_owned(),
                String::from_utf8_lossy(record).into_owned(),
            ));
        });
        (proxy, captured)
    }

    // The cleaner removes a rejected record after the request that rejected it
    // has been answered. A job that turns uploads on meanwhile must not have
    // its sweep publish what an earlier read-only job produced.
    #[test]
    fn a_rejected_record_stays_rejected_until_the_cleaner_removes_it() {
        let dir = std::env::temp_dir().join(format!("tuist-rejected-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        let spool = dir.join("cas").join("tuist-spool");
        std::fs::create_dir_all(&spool).expect("spool");
        let registry = dir.join("registry");
        let record_policy = |upload: bool| {
            std::fs::write(
                sources_path_for(&registry),
                format!(r#"{{"tuist/app":{{"trunk":"main","upload":{upload}}}}}"#),
            )
            .expect("sources");
        };
        record_policy(false);
        let (proxy, captured) = capturing_proxy(registry.clone());
        let (release, released) = std::sync::mpsc::channel::<()>();
        let released = Mutex::new(released);
        proxy.spool_cleaner.configure(1, move |item| {
            let _ = released.lock().unwrap().recv_timeout(Duration::from_secs(10));
            proxy.clean_spooled(&String::from_utf8_lossy(&item));
        });
        let cas_path = dir.join("cas").to_string_lossy().into_owned();
        let record = spool.join("1234-0");
        std::fs::write(&record, b"record").expect("record");
        let record_path = record.to_string_lossy().into_owned();

        proxy.enqueue_publish(&cas_path, "tuist/app", &record_path);
        // The next job turns uploads on, and a sweep finds the record while the
        // cleaner has not got to it yet.
        record_policy(true);
        proxy.source_cache.lock().unwrap().clear();
        proxy.enqueue_publish(&cas_path, "tuist/app", &record_path);

        release.send(()).unwrap();
        assert!(wait_until_gone(&record), "the cleaner removes the record");
        proxy.publisher.drain_stop_timeout(Duration::from_secs(10));
        assert!(
            captured.lock().unwrap().is_empty(),
            "a record rejected under the read-only policy is never published"
        );
        assert!(proxy.spool_ledger.decisions.lock().unwrap().is_empty());
        std::fs::remove_dir_all(&dir).ok();
    }

    // A record's tags are the ones of its first acceptance. The publisher binds
    // them to the sidecar later, and until then a sweep that accepts the record
    // again after the branch changed must queue it under the same tags, or
    // whichever copy is bound first decides which view the record lands in.
    #[test]
    fn a_record_keeps_its_first_accepted_tags_until_they_are_bound() {
        let dir = std::env::temp_dir().join(format!("tuist-first-tags-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        let spool = dir.join("cas").join("tuist-spool");
        std::fs::create_dir_all(&spool).expect("spool");
        let registry = dir.join("registry");
        let record_branch = |branch: &str| {
            std::fs::write(
                sources_path_for(&registry),
                format!(r#"{{"tuist/app":{{"trunk":"main","branch":"{branch}"}}}}"#),
            )
            .expect("sources");
        };
        record_branch("main");
        let (proxy, captured) = capturing_proxy(registry.clone());
        let cas_path = dir.join("cas").to_string_lossy().into_owned();
        let record = spool.join("1234-0");
        std::fs::write(&record, b"record").expect("record");
        let record_path = record.to_string_lossy().into_owned();
        let claimed = spool.join("1234-0.claim-9").to_string_lossy().into_owned();

        proxy.enqueue_publish(&cas_path, "tuist/app", &record_path);
        record_branch("feature");
        proxy.source_cache.lock().unwrap().clear();
        proxy.enqueue_publish(&cas_path, "tuist/app", &claimed);
        proxy.publisher.drain_stop_timeout(Duration::from_secs(10));

        let branches: Vec<String> = captured.lock().unwrap().iter().map(|(branch, _)| branch.clone()).collect();
        assert!(!branches.is_empty());
        assert!(
            branches.iter().all(|branch| branch == "main"),
            "every copy of the record is queued under its first acceptance: {branches:?}"
        );

        // Once bound, the sidecar carries the decision, and a copy accepted
        // afterwards under the new branch still publishes under the first.
        let bound = proxy.bind_tags(&cas_path, &record_path, ("main".into(), "main".into()));
        assert_eq!(bound.0, "main");
        assert!(proxy.spool_ledger.decisions.lock().unwrap().is_empty());
        let later = proxy.bind_tags(&cas_path, &claimed, ("feature".into(), "main".into()));
        assert_eq!(later.0, "main");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn requests_past_the_limit_are_refused_until_a_place_frees() {
        let limit = RequestLimit::new(2);
        let first = limit.acquire().expect("under the limit");
        let _second = limit.acquire().expect("at the limit");
        assert!(limit.acquire().is_none());
        limit.note_refused("at its limit");
        limit.note_refused("at its limit");
        assert!(limit.saturated.load(Ordering::Acquire));
        assert_eq!(limit.refused.load(Ordering::Acquire), 2);

        let control: Vec<_> = (0..MAX_CONCURRENT_CONTROL_REQUESTS)
            .map(|_| limit.acquire_control().expect("control requests have places of their own"))
            .collect();
        assert!(limit.acquire_control().is_none(), "and a limit of their own");
        drop(control);

        drop(first);
        assert!(limit.acquire().is_some(), "a finished request frees its place");
        assert!(!limit.saturated.load(Ordering::Acquire), "which ends the episode");
    }

    // Handlers that are not finishing would not finish for a queue either, so
    // a proxy at its limit answers the next request at once, as an error the
    // plugin turns into a local miss, instead of starting another thread.
    #[test]
    fn a_saturated_proxy_refuses_new_requests_promptly_and_recovers() {
        let (dir, registry) = drain_fixture("saturated");
        let spool = dir.join("cas").join("tuist-spool");
        std::fs::write(spool.join("1234-0"), b"record").expect("record");
        let (release, released) = std::sync::mpsc::channel::<()>();
        let released = Mutex::new(released);
        let proxy = proxy_with_publisher(registry, move |record_path| {
            let _ = released.lock().unwrap().recv_timeout(Duration::from_secs(20));
            remove_record(record_path);
        });
        proxy.requests.limit.store(2, Ordering::Relaxed);
        let socket = dir.join("proxy.sock");
        let listener = UnixListener::bind(&socket).expect("bind");
        std::thread::spawn(move || proxy.serve(listener));
        let socket_path = socket.to_string_lossy().into_owned();
        let client = crate::proxy_proto::ProxyClient {
            socket_path: socket_path.clone(),
        };
        let cas_path = dir.join("cas").to_string_lossy().into_owned();

        // Two drains hold both places while the publication they wait on is
        // blocked.
        let drains: Vec<_> = (0..2)
            .map(|_| {
                let client = crate::proxy_proto::ProxyClient {
                    socket_path: socket_path.clone(),
                };
                let cas_path = cas_path.clone();
                std::thread::spawn(move || {
                    client.drain(&cas_path, "tuist/mastodon", Duration::from_secs(15))
                })
            })
            .collect();
        let deadline = Instant::now() + Duration::from_secs(5);
        while proxy.requests.in_flight.load(Ordering::Acquire) < 2 {
            assert!(Instant::now() < deadline, "both drains are being handled");
            std::thread::sleep(Duration::from_millis(5));
        }

        let started = Instant::now();
        let refused = client.resolve("/nowhere", "", b"saturated-key");
        assert!(
            matches!(&refused, Err(error) if error.contains(SATURATED_ERROR)),
            "{:?}",
            refused.as_ref().err()
        );
        assert!(started.elapsed() < Duration::from_secs(1), "and refused at once");
        assert_eq!(
            client.drain(&dir.join("never-built").to_string_lossy(), "tuist/mastodon", Duration::from_secs(5)),
            Ok(0),
            "a teardown's drain is still answered past the limit"
        );

        release.send(()).unwrap();
        for drain in drains {
            assert_eq!(drain.join().unwrap(), Ok(0));
        }
        let deadline = Instant::now() + Duration::from_secs(5);
        while proxy.requests.in_flight.load(Ordering::Acquire) > 0 {
            assert!(Instant::now() < deadline, "the drains' places are freed");
            std::thread::sleep(Duration::from_millis(5));
        }
        assert!(
            matches!(
                client.resolve("/nowhere", "", b"saturated-key"),
                Ok(crate::proxy_proto::Resolution::Miss)
            ),
            "capacity comes back once the handlers finish"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn upgrade_requires_a_quiet_drained_proxy_and_new_requests_revoke_it() {
        let proxy = test_proxy();
        let now = Duration::from_secs(30);
        proxy.allow_idle_upgrade_at(Duration::from_secs(29));
        assert!(!proxy.can_exit_for_upgrade_at(now));
        let request = proxy.requests.acquire().unwrap();
        proxy.allow_idle_upgrade_at(now);
        assert!(!proxy.can_exit_for_upgrade_at(now));
        drop(request);
        let control = proxy.requests.acquire_control().unwrap();
        proxy.allow_idle_upgrade_at(now);
        assert!(!proxy.can_exit_for_upgrade_at(now));
        drop(control);
        proxy.allow_idle_upgrade_at(now);
        assert!(proxy.can_exit_for_upgrade_at(now));
        proxy.request_revision.fetch_add(1, Ordering::AcqRel);
        assert!(!proxy.can_exit_for_upgrade_at(now), "even a finished new connection revokes the check");
        proxy.last_request_ms.store(30_000, Ordering::Release);
        proxy.allow_idle_upgrade_at(now);
        assert!(!proxy.can_exit_for_upgrade_at(now));
        proxy.allow_idle_upgrade_at(Duration::from_secs(60));
        assert!(proxy.can_exit_for_upgrade_at(Duration::from_secs(60)));
    }

    #[test]
    fn upgrade_waits_for_publications_and_unreadable_spools() {
        let (dir, registry) = drain_fixture("upgrade");
        let proxy = registry_proxy(&registry);
        let cas_path = dir.join("cas");
        proxy.path_instance.lock().unwrap().insert(cas_path.to_string_lossy().into_owned(), "tuist/app".into());
        let spool = cas_path.join("tuist-spool");
        std::fs::create_dir_all(&spool).unwrap();
        let now = Duration::from_secs(30);
        std::fs::write(spool.join("record.claim-42"), b"owed").unwrap();
        proxy.allow_idle_upgrade_at(now);
        assert!(!proxy.can_exit_for_upgrade_at(now));
        std::fs::remove_file(spool.join("record.claim-42")).unwrap();
        std::fs::write(spool.join("record.tags"), b"sidecar").unwrap();
        proxy.allow_idle_upgrade_at(now);
        assert!(proxy.can_exit_for_upgrade_at(now));
        std::fs::remove_dir_all(&spool).unwrap();
        std::fs::write(&spool, b"not a directory").unwrap();
        proxy.allow_idle_upgrade_at(now);
        assert!(!proxy.can_exit_for_upgrade_at(now), "a failed read is not a drained spool");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn upgrade_waits_for_background_work() {
        let proxy = test_proxy();
        let now = Duration::from_secs(30);
        let work = proxy.stalls.begin("/cas", "opening the store");
        proxy.allow_idle_upgrade_at(now);
        assert!(!proxy.can_exit_for_upgrade_at(now));
        drop(work);
        let (release, released) = std::sync::mpsc::channel();
        let released = Mutex::new(released);
        proxy.publisher.configure(1, move |_| { released.lock().unwrap().recv().unwrap(); });
        proxy.publisher.enqueue(b"publication".to_vec());
        proxy.allow_idle_upgrade_at(now);
        assert!(!proxy.can_exit_for_upgrade_at(now));
        release.send(()).unwrap();
        assert!(proxy.publisher.wait_idle(Duration::from_secs(5)));
        proxy.allow_idle_upgrade_at(now);
        assert!(proxy.can_exit_for_upgrade_at(now));
        proxy.publisher.drain_stop_timeout(Duration::from_secs(5));
    }

    #[test]
    fn previous_protocol_materializes_before_replying_and_unknown_versions_are_rejected() {
        if run_in_cas_subprocess() { return; }
        let source_dir = TempCasDir::new("v1-source");
        let source = path_state_for(&source_dir.path());
        let child = store_probe_object(source, b"v1-child");
        let root = store_probe_object_with_refs(source, b"v1-root", &[child.clone()]);
        let remote = test_proxy().remote_for("tuist/compatibility");
        let (mut manifest, blobs) = walk_closure(source, &root, &remote).unwrap();
        for (entry, (contents, _)) in manifest.iter_mut().zip(blobs) { entry.contents = contents; }
        for (version, complete) in [(1, true), (1, false), (2, true), (3, true)] {
            let dir = TempCasDir::new(&format!("v1-target-{version}-{complete}"));
            let proxy = test_proxy();
            proxy.snapshots.lock().unwrap().insert("tuist/compatibility".into(), SnapshotState::Absent {
                checked: Instant::now(), retry_after: Duration::from_secs(3600),
            });
            let state = opened_path_state(proxy, &dir.path());
            let mut instructions = manifest.clone();
            if !complete {
                instructions.iter_mut().find(|entry| entry.llcas_digest == child).unwrap().contents = Some(vec![0]);
            }
            register_instructions(state, &instructions);
            state.resolved.lock().unwrap().insert(b"key".to_vec(), Resolution::Candidate(root.clone()));
            let (mut client, server) = UnixStream::pair().unwrap();
            proxy.dispatch(Request {
                version, op: OP_RESOLVE, cas_path: dir.path(),
                instance: "tuist/compatibility".into(), payload: b"key".to_vec(),
            }, server).unwrap();
            let (status, _) = crate::proxy_proto::read_response(&mut client).unwrap();
            if version == 1 && !complete {
                assert_ne!(status, STATUS_HIT, "a legacy client cannot repair a missing child");
            } else {
                assert_eq!(status, if version <= 2 { STATUS_HIT } else { STATUS_ERROR });
            }
            assert_eq!(state.graph_present(&root), version == 1 && complete,
                "only the legacy client must receive an already complete graph");
        }
    }

    include!("proxy_cold_replay_benchmark.rs");

}
