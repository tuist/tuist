//! Tuist CAS plugin: an LLVM CAS plugin (llcas ABI v0.1) that wraps Xcode's
//! libToolchainCASPlugin for local storage and hashing, and adds kura-backed
//! remoteness over the Bazel Remote Execution API (see reapi.rs).
//!
//! This plugin owns all remote traffic. `COMPILATION_CACHE_REMOTE_SERVICE_PATH`
//! points at our proxy's socket, but Xcode's own remote client never sees it: we
//! consume the matching `remote-service-path` option below rather than forwarding
//! it to the wrapped plugin. The setting is still required, because it is what
//! turns on the build system's clang caching lane, which routes C, Objective-C,
//! precompiled modules and headers through whichever CAS plugin is configured.
//! Without it, only Swift compilations are shared.
//!
//! With that option the build system asks every key twice: a local-only lookup
//! (`globally = false`) on its scheduling thread, then a key query
//! (`globally = true`) that runs alongside the rest of the build. Only the key
//! query reaches the remote, so no lookup holds up task scheduling. Inside the
//! build service a local-only lookup stays local on every handle, including the
//! ones the Swift driver opens from compiler flags while it plans a module,
//! which never carry the option. A compiler frontend's CAS created without the
//! option reads through to the remote on every lookup.

pub mod analytics;
pub mod certificate_trust;
#[cfg(test)]
mod certificate_trust_tests;
pub mod endpoint;
pub mod job_end;
pub mod proxy;
pub mod proxy_failure;
pub mod proxy_proto;
pub mod proxy_upgrade;
pub mod prefetch;
pub mod reapi;
pub mod chunk_cache;
pub mod token;
pub mod types;
pub mod upstream;

use std::ffi::{c_char, c_void, CStr, CString};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, OnceLock};

use proxy_proto::{ProxyClient, Resolution};
use reapi::OpStats;
use types::*;
use upstream::Upstream;

// --- Global upstream table ---------------------------------------------------

static UPSTREAM: OnceLock<Result<&'static Upstream, String>> = OnceLock::new();

/// Resolves the path to Apple's `libToolchainCASPlugin.dylib`. Shared with the
/// `tuist-cas-proxy` binary so the plugin and the proxy agree on how to find the
/// upstream (including the `xcode-select` fallback for versioned Xcode installs).
pub fn upstream_path() -> String {
    if let Ok(path) = std::env::var("TUIST_CAS_UPSTREAM_PLUGIN") {
        return path;
    }
    // Resolve the active developer dir: explicit DEVELOPER_DIR, then
    // `xcode-select -p` (the system's active Xcode, which handles versioned
    // install paths like /Applications/Xcode-26.5.0.app), then the default
    // location as a last resort. Without the xcode-select fallback a launchd or
    // CI context that sets neither env would silently degrade every resolve to a
    // local miss on any non-default Xcode install.
    let developer_dir = std::env::var("DEVELOPER_DIR")
        .ok()
        .filter(|dir| !dir.is_empty())
        .or_else(xcode_select_developer_dir)
        .unwrap_or_else(|| "/Applications/Xcode.app/Contents/Developer".into());
    format!("{developer_dir}/usr/lib/libToolchainCASPlugin.dylib")
}

/// The active developer directory reported by `xcode-select -p`, or `None` when
/// the tool is missing or fails.
fn xcode_select_developer_dir() -> Option<String> {
    let output = std::process::Command::new("xcode-select")
        .arg("-p")
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    let path = String::from_utf8_lossy(&output.stdout).trim().to_string();
    (!path.is_empty()).then_some(path)
}

fn upstream() -> Result<&'static Upstream, String> {
    UPSTREAM
        .get_or_init(|| unsafe {
            Upstream::load(&upstream_path()).map(|up| &*Box::leak(Box::new(up)))
        })
        .clone()
        .map_err(|e| e)
}

// --- String ownership ----------------------------------------------------------
// Every string handed to the client is allocated by us (CString), because the
// client releases all strings through our llcas_string_dispose. Strings coming
// back from the upstream plugin are copied and immediately released upstream.

fn own_string(s: &str) -> *mut c_char {
    CString::new(s.replace('\0', "?"))
        .unwrap_or_default()
        .into_raw()
}

unsafe fn adopt_upstream_string(up: &Upstream, s: *mut c_char) -> *mut c_char {
    if s.is_null() {
        return std::ptr::null_mut();
    }
    let copy = own_string(&CStr::from_ptr(s).to_string_lossy());
    (up.llcas_string_dispose)(s);
    copy
}

#[track_caller]
unsafe fn set_error(error: *mut *mut c_char, message: &str) {
    log_client_error(message);
    if !error.is_null() {
        *error = own_string(message);
    }
}

/// Every error the plugin produces or forwards is logged first, with the call site
/// that produced it: a client that cannot convert the error aborts, taking the
/// message with it (see `object_lookup_failure_as_not_found`).
#[track_caller]
fn log_client_error(message: &str) {
    log_line(&format!(
        "llcas call failed ({}): {message}",
        std::panic::Location::caller()
    ));
}

/// A failed object load or containment check is answered as not found, with the
/// error already logged.
///
/// LLVM's plugin client wraps every returned error as `inconvertibleErrorCode()`,
/// and its CAS-backed file system converts lookup errors with `errorToErrorCode`,
/// which aborts the process on that code. Xcode runs dependency scans inside its
/// build service, so a failed lookup there takes down the build service and every
/// task in flight. A not-found load reaches the same callers as an
/// `invalid_argument` "missing object" error, and an absent object is loaded or
/// stored again, so either fails only the task that needed the object.
unsafe fn object_lookup_failure_as_not_found(
    result: llcas_lookup_result_t,
    error: *mut *mut c_char,
) -> llcas_lookup_result_t {
    if result != LLCAS_LOOKUP_RESULT_ERROR {
        return result;
    }
    if !error.is_null() {
        llcas_string_dispose(*error);
        *error = std::ptr::null_mut();
    }
    log_line("answered the failed object lookup as not found");
    LLCAS_LOOKUP_RESULT_NOTFOUND
}

/// Runs `body`, catching any panic so it can never unwind across an
/// `extern "C"` boundary. A panic escaping a `#[no_mangle] extern "C"` function
/// aborts the whole process (the compiler / build service) instead of degrading
/// to a local miss, which is the invariant this plugin promises. On a panic,
/// writes `message` into `error` (when non-null) and returns `sentinel`. The
/// async llcas paths already guard their impl calls this way; this brings the
/// synchronous entry points that run our own logic (remote resolves, mutex
/// locks) to parity.
unsafe fn ffi_guard<R>(
    error: *mut *mut c_char,
    sentinel: R,
    message: &str,
    body: impl FnOnce() -> R,
) -> R {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(body)).unwrap_or_else(|_| {
        set_error(error, message);
        sentinel
    })
}

#[track_caller]
unsafe fn adopt_error(up: &Upstream, error_in: *mut c_char, error_out: *mut *mut c_char) {
    let adopted = adopt_upstream_string(up, error_in);
    if !adopted.is_null() {
        log_client_error(&CStr::from_ptr(adopted).to_string_lossy());
    }
    if error_out.is_null() {
        llcas_string_dispose(adopted);
        return;
    }
    *error_out = adopted;
}

/// Like `adopt_error`, but for the paths that must INSPECT the failure rather than
/// forward it.
unsafe fn take_upstream_error(up: &Upstream, error: *mut c_char) -> String {
    if error.is_null() {
        return String::new();
    }
    let message = CStr::from_ptr(error).to_string_lossy().into_owned();
    (up.llcas_string_dispose)(error);
    message
}

// --- Handles -------------------------------------------------------------------

struct OptionsState {
    ondisk_path: Option<CString>,
    client_version: Option<(u32, u32)>,
    options: Vec<(CString, CString)>,
}

// Uploader items are "publish records": key digest, value digest, and the
// path of the write-ahead spool file backing them. Publication is durable
// against process death: most compiler processes exit WITHOUT calling
// llcas_cas_dispose (measured: 874 of 877 putters in one build), so anything
// held only in memory is lost. The record file is written before the enqueue
// and deleted only after the value graph and the entry have been uploaded;
// leftover records are swept by later plugin instances.
pub struct PublishRecord {
    pub key: Vec<u8>,
    pub value_digest: Vec<u8>,
    pub spool_path: Option<std::path::PathBuf>,
}

impl PublishRecord {
    fn encode_body(&self) -> Vec<u8> {
        let mut body = Vec::with_capacity(2 + self.key.len() + self.value_digest.len());
        body.extend_from_slice(&(self.key.len() as u16).to_be_bytes());
        body.extend_from_slice(&self.key);
        body.extend_from_slice(&self.value_digest);
        body
    }

    pub fn decode_body(body: &[u8], spool_path: Option<std::path::PathBuf>) -> Option<Self> {
        if body.len() < 2 {
            return None;
        }
        let key_len = u16::from_be_bytes([body[0], body[1]]) as usize;
        if body.len() < 2 + key_len {
            return None;
        }
        Some(Self {
            key: body[2..2 + key_len].to_vec(),
            value_digest: body[2 + key_len..].to_vec(),
            spool_path,
        })
    }
}

/// Reads a boolean env var, treating unset as `default` and `0`/`false`/`no`/`off`
/// (case-insensitive) as false; any other value is true.
fn env_bool(name: &str, default: bool) -> bool {
    match std::env::var(name) {
        Ok(value) => !matches!(
            value.trim().to_ascii_lowercase().as_str(),
            "0" | "false" | "no" | "off"
        ),
        Err(_) => default,
    }
}

/// The well-known per-machine proxy socket. Both the plugin (as its ⌘B
/// fallback) and the proxy binary (as its default bind path) resolve it, so
/// an Xcode ⌘B build with no CLI environment still finds a running proxy. A
/// per-user path keeps the socket off the world-readable `/tmp`.
///
/// This is the *default* state location (`~/.local/state/tuist`), matching where
/// the CLI keeps `cas_analytics.db` and where the old daemon's socket lived.
/// Deliberately anchored to `HOME` and NOT honoring `XDG_STATE_HOME`, unlike the
/// CLI's `Environment.stateDirectory`: the plugin resolves this itself inside
/// compiler frontends (an Xcode ⌘B build carries no CLI environment), so it must
/// agree with the launchd proxy from `HOME` alone.
///
/// With `HOME` unset or empty it falls back to the user's passwd entry, which is
/// where the CLI's `NSHomeDirectory()` looks first, and with neither there is no
/// well-known socket.
/// It must never fall back to a shared directory such as `/tmp`: another user
/// could bind that name first and answer this user's cache lookups.
pub fn default_proxy_socket() -> Option<String> {
    let home = std::env::var("HOME")
        .ok()
        .filter(|home| !home.is_empty())
        .or_else(passwd_home)?;
    Some(format!("{home}/.local/state/tuist/cas-proxy.sock"))
}

/// The proxy socket a client or the proxy itself uses: `TUIST_CAS_PROXY_SOCKET`
/// when set, else `default_proxy_socket`.
pub fn proxy_socket() -> Option<String> {
    std::env::var("TUIST_CAS_PROXY_SOCKET")
        .ok()
        .filter(|socket| !socket.is_empty())
        .or_else(default_proxy_socket)
}

fn passwd_home() -> Option<String> {
    let mut buffer = vec![0 as c_char; 16 * 1024];
    let mut entry: libc::passwd = unsafe { std::mem::zeroed() };
    let mut found: *mut libc::passwd = std::ptr::null_mut();
    let status = unsafe {
        libc::getpwuid_r(
            libc::geteuid(),
            &mut entry,
            buffer.as_mut_ptr(),
            buffer.len(),
            &mut found,
        )
    };
    if status != 0 || found.is_null() || entry.pw_dir.is_null() {
        return None;
    }
    let home = unsafe { std::ffi::CStr::from_ptr(entry.pw_dir) }
        .to_str()
        .ok()?
        .to_string();
    (!home.is_empty()).then_some(home)
}

/// The value of a plugin option the build system passed to `set_option`
/// (e.g. `tuist-instance`), or `None` when absent or empty.
///
/// A `tuist-*` option that was not passed on its own is read from the query of
/// `remote-service-path` (`<socket>?tuist-instance=<account/project>`), the one
/// option the handles the build system opens itself get (swift-build's
/// `CASOptions.pluginOptions`). It is an opt-in for builds where nothing else
/// names their project to those handles (see `DECLARED_INSTANCES`): a project
/// with no Swift built outside the CLI. Xcode never opens the path itself: this
/// plugin consumes the option.
fn option_value(state: &OptionsState, name: &str) -> Option<String> {
    let passed = |name: &str| {
        state
            .options
            .iter()
            .find(|(option_name, _)| option_name.to_string_lossy() == name)
            .map(|(_, value)| value.to_string_lossy().into_owned())
            .filter(|value| !value.is_empty())
    };
    passed(name).or_else(|| {
        if !name.starts_with("tuist-") {
            return None;
        }
        remote_service_path_option(&passed("remote-service-path")?, name)
    })
}

/// The value of `name` in the query of a `remote-service-path`.
fn remote_service_path_option(path: &str, name: &str) -> Option<String> {
    let (_, query) = path.split_once('?')?;
    query
        .split('&')
        .filter_map(|pair| pair.split_once('='))
        .find(|(key, _)| *key == name)
        .map(|(_, value)| value.to_string())
        .filter(|value| !value.is_empty())
}

/// Whether this build publishes value graphs (`xcodeCache(upload:)`). Prefers
/// the `tuist-upload` plugin option (baked into build settings by `tuist
/// generate`, so it reaches every frontend including a ⌘B build with no CLI
/// env), then the `TUIST_CAS_UPLOAD` env, then defaults to on. An explicit
/// `false` on either channel disables publishing; read hits are unaffected.
fn resolve_upload(state: &OptionsState) -> bool {
    match option_value(state, "tuist-upload") {
        Some(value) => !value.eq_ignore_ascii_case("false"),
        None => env_bool("TUIST_CAS_UPLOAD", true),
    }
}

/// Whether a local-only lookup (`globally = false`) answers a local miss without
/// asking the remote.
///
/// The build system marks its own handles with `remote-service-path` and runs a
/// key query (`globally = true`) for every local miss, so their local-only lookups
/// never need the remote. The Swift driver runs inside the build service too and
/// opens a handle of its own from the compiler flags, which carry only the
/// `tuist-*` options. While it plans a module it asks that handle locally whether
/// every explicit module dependency is already built, before the build system has
/// materialized any of them, so reading through turned each of those questions into
/// a serial remote round trip inside "Planning Swift module". Compiler frontends
/// still read through: they are not the build service.
fn local_lookups_stay_local(remote_service_path: bool, in_build_service: bool) -> bool {
    remote_service_path || in_build_service
}

/// The project each store was declared for by a handle in this process, which a
/// handle opened on the same store without a project of its own uses.
///
/// The handles the build system opens itself, which run every cache key query
/// (Swift and Clang), get `remote-service-path` and no other option (swift-build's
/// `CASOptions.pluginOptions`), while the `tuist-*` flags in `OTHER_SWIFT_FLAGS`
/// reach compiler processes only. But the build service also opens a handle from
/// those flags for the Swift driver, which plans modules there. Without this, every
/// key query declared no instance, and on a store the proxy had not registered (a
/// CI host reset between jobs) answered a miss without asking the remote until a
/// compiler declared the instance. A build with no Swift has no such handle.
///
/// A store two different projects declare in one process (Xcode's shared build
/// service with the default DerivedData) is left with no project to inherit, so
/// the proxy's registry decides, as before.
static DECLARED_INSTANCES: OnceLock<DeclaredInstances> = OnceLock::new();

type DeclaredInstances = Mutex<std::collections::HashMap<std::path::PathBuf, Option<String>>>;

fn declared_instances() -> &'static DeclaredInstances {
    DECLARED_INSTANCES.get_or_init(|| Mutex::new(std::collections::HashMap::new()))
}

fn declare_instance(store: &std::path::Path, instance: &str) {
    let mut declared = declared_instances().lock().unwrap_or_else(|poison| poison.into_inner());
    declared
        .entry(store.to_path_buf())
        .and_modify(|current| {
            if current.as_deref() != Some(instance) {
                *current = None;
            }
        })
        .or_insert_with(|| Some(instance.to_string()));
}

fn inherited_instance(store: &std::path::Path) -> Option<String> {
    let declared = declared_instances().lock().unwrap_or_else(|poison| poison.into_inner());
    declared.get(store).cloned().flatten()
}

static LOGGED_INHERITANCE: AtomicBool = AtomicBool::new(false);

struct CasState {
    up: &'static Upstream,
    cas: llcas_cas_t,
    // All remote work is delegated to the per-machine proxy over a unix
    // socket; this process runs no gRPC client at all. Always present: an
    // unconfigured socket resolves to the well-known path, and a proxy that is
    // not listening degrades per op rather than up front.
    proxy: ProxyClient,
    // The account/project this build's cache belongs to, declared to the proxy
    // so it routes to the right instance. Empty when neither the plugin options
    // nor the environment name one; `instance()` then inherits the project another
    // handle declared for the same store, else the proxy falls back to its
    // cas_path registry.
    proxy_instance: String,
    // The canonical store path, the key of `DECLARED_INSTANCES`.
    store_key: Option<std::path::PathBuf>,
    // Upload policy from `xcodeCache(upload:)`. When false, read hits still work
    // but no value graphs are published (the read path is unchanged). Carried by
    // the `tuist-upload` plugin option (so it reaches every frontend, including a
    // ⌘B build) with the `TUIST_CAS_UPLOAD` env as a fallback; see resolve_upload.
    upload: bool,
    // See `local_lookups_stay_local`.
    local_lookups_stay_local: bool,
    // (key -> value digest) associations served FROM the remote by this
    // process, so the client's end-of-job re-puts of replayed results skip
    // the publish path entirely (see actioncache_put_remote).
    remote_hits: Mutex<std::collections::HashMap<Vec<u8>, Vec<u8>>>,
    created_at: std::time::Instant,
    cas_dir: Option<std::path::PathBuf>,
    // Uploads value-object graphs on actioncache_put. Deliberately NOT hooked
    // on store_object: the compiler stores input ingests and scan trees every
    // build (warm included), and mirroring those re-uploads the world.
    // The client puts the same (key, value) many times per build; only the
    // first becomes a publication. Publish items carry unique spool paths, so
    // the queue's content dedup cannot do this.
    published: Mutex<std::collections::HashSet<(Vec<u8>, Vec<u8>)>>,
    // Value graphs share children heavily across keys; without these caches a
    // warm build re-fetches (read side) and re-compresses/re-hashes (publish
    // side) the same nodes once per referencing key.
    known_local: Mutex<std::collections::HashSet<Vec<u8>>>,
    stats_remote_entry_hits: AtomicU64,
    stats_remote_misses: AtomicU64,
    // Both count keys that stay uncacheable for the life of the store generation
    // (tuist/tuist#12245).
    stats_unbacked_local_hits: AtomicU64,
    stats_poisoned_puts: AtomicU64,
    // Remote candidates returned as compiler misses because their graph was
    // unavailable. Keep the diagnostic name stable; these also defer the put.
    stats_deferred_puts: AtomicU64,
    // Time spent resolving demand-driven remote work (entry read-through and
    // object-load materialization). This bounds how far warm-remote can sit
    // above the local-replay floor due to fetching, as opposed to overheads.
    stats_demand_wait_ms: AtomicU64,
    // Local CAS ingestion, split by writer: the client's own store_object
    // calls (input ingests, scan trees, computed outputs) vs stores performed
    // by this plugin while materializing fetched nodes. Comparing these
    // between a warm-remote build and a kept-CAS floor build attributes the
    // gap between them.
    stats_client_store: OpStats,
    stats_client_store_bytes: AtomicU64,
    stats_mat_store: OpStats,
    stats_mat_store_bytes: AtomicU64,
    stats_local_put_ms: AtomicU64,
    queries: Arc<QueryTracker>,
}

#[derive(Default)]
struct QueryTracker {
    pending: Mutex<usize>,
    done: Condvar,
}

type QueryJob = Box<dyn FnOnce() + Send>;

fn dispatch_query(job: QueryJob) -> Result<(), QueryJob> {
    static QUERIES: OnceLock<Option<std::sync::mpsc::SyncSender<QueryJob>>> = OnceLock::new();
    let sender = QUERIES.get_or_init(|| {
        let (sender, receiver) = std::sync::mpsc::sync_channel::<QueryJob>(256);
        let receiver = Arc::new(Mutex::new(receiver));
        let mut started = 0;
        for _ in 0..16 {
            let receiver = Arc::clone(&receiver);
            if std::thread::Builder::new().name("cas-query".into()).spawn(move || loop {
                let job = receiver.lock().unwrap().recv();
                let Ok(job) = job else { return };
                job();
            }).is_ok() {
                started += 1;
            }
        }
        (started != 0).then_some(sender)
    });
    let Some(sender) = sender else { return Err(job) };
    sender.try_send(job).map_err(|error| match error {
        std::sync::mpsc::TrySendError::Full(job) | std::sync::mpsc::TrySendError::Disconnected(job) => job,
    })
}

thread_local! {
    static IN_QUERY_CALLBACK: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

struct QueryCallback(bool);

impl QueryCallback {
    fn enter() -> Self {
        Self(IN_QUERY_CALLBACK.replace(true))
    }
}

impl Drop for QueryCallback {
    fn drop(&mut self) {
        IN_QUERY_CALLBACK.set(self.0);
    }
}

struct QueryCompletion(Arc<QueryTracker>);

impl Drop for QueryCompletion {
    fn drop(&mut self) {
        let mut queries = self.0.pending.lock().unwrap();
        *queries -= 1;
        self.0.done.notify_all();
    }
}

/// Process CPU (user+system) in milliseconds, for attributing wall-time gaps
/// to actual compute per process class.
fn process_cpu_ms() -> u64 {
    unsafe {
        let mut usage: libc::rusage = std::mem::zeroed();
        if libc::getrusage(libc::RUSAGE_SELF, &mut usage) != 0 {
            return 0;
        }
        let user = usage.ru_utime.tv_sec as u64 * 1000 + usage.ru_utime.tv_usec as u64 / 1000;
        let system = usage.ru_stime.tv_sec as u64 * 1000 + usage.ru_stime.tv_usec as u64 / 1000;
        user + system
    }
}

unsafe fn cas_state<'a>(cas: llcas_cas_t) -> &'a CasState {
    &*(cas as *const CasState)
}

/// Records elapsed demand wait on drop so every early return is counted.
struct DemandWaitGuard<'a> {
    state: &'a CasState,
    started: std::time::Instant,
}

impl Drop for DemandWaitGuard<'_> {
    fn drop(&mut self) {
        self.state
            .stats_demand_wait_ms
            .fetch_add(self.started.elapsed().as_millis() as u64, Ordering::Relaxed);
    }
}

enum CancelToken {
    Ours(#[allow(dead_code)] Arc<AtomicBool>),
    // Constructed only when an upstream async path hands us its token; the
    // current sync-answering paths use Ours, but dispose/cancel must handle it.
    #[allow(dead_code)]
    Upstream(&'static Upstream, llcas_cancellable_t),
}

// --- Version -------------------------------------------------------------------

#[no_mangle]
pub extern "C" fn llcas_get_plugin_version(major: *mut u32, minor: *mut u32) {
    unsafe {
        if !major.is_null() {
            *major = LLCAS_VERSION_MAJOR;
        }
        if !minor.is_null() {
            *minor = LLCAS_VERSION_MINOR;
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn llcas_string_dispose(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cancellable_cancel(token: llcas_cancellable_t) {
    if token.is_null() {
        return;
    }
    match &*(token as *const CancelToken) {
        CancelToken::Ours(flag) => flag.store(true, Ordering::Relaxed),
        CancelToken::Upstream(up, inner) => {
            if let Some(cancel) = up.llcas_cancellable_cancel {
                cancel(*inner);
            }
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cancellable_dispose(token: llcas_cancellable_t) {
    if token.is_null() {
        return;
    }
    let boxed = Box::from_raw(token as *mut CancelToken);
    if let CancelToken::Upstream(up, inner) = *boxed {
        if let Some(dispose) = up.llcas_cancellable_dispose {
            dispose(inner);
        }
    }
}

fn ours_cancel_token(slot: *mut llcas_cancellable_t) -> Arc<AtomicBool> {
    let flag = Arc::new(AtomicBool::new(false));
    if !slot.is_null() {
        unsafe {
            *slot = Box::into_raw(Box::new(CancelToken::Ours(Arc::clone(&flag)))) as llcas_cancellable_t;
        }
    }
    flag
}

// --- Options -------------------------------------------------------------------

#[no_mangle]
pub extern "C" fn llcas_cas_options_create() -> llcas_cas_options_t {
    Box::into_raw(Box::new(OptionsState {
        ondisk_path: None,
        client_version: None,
        options: Vec::new(),
    })) as llcas_cas_options_t
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_options_dispose(options: llcas_cas_options_t) {
    if !options.is_null() {
        drop(Box::from_raw(options as *mut OptionsState));
    }
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_options_set_client_version(
    options: llcas_cas_options_t,
    major: u32,
    minor: u32,
) {
    (*(options as *mut OptionsState)).client_version = Some((major, minor));
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_options_set_ondisk_path(
    options: llcas_cas_options_t,
    path: *const c_char,
) {
    (*(options as *mut OptionsState)).ondisk_path = Some(CStr::from_ptr(path).to_owned());
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_options_set_option(
    options: llcas_cas_options_t,
    name: *const c_char,
    value: *const c_char,
    _error: *mut *mut c_char,
) -> bool {
    (*(options as *mut OptionsState))
        .options
        .push((CStr::from_ptr(name).to_owned(), CStr::from_ptr(value).to_owned()));
    false
}

// --- CAS lifecycle ---------------------------------------------------------------

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_create(
    options: llcas_cas_options_t,
    error: *mut *mut c_char,
) -> llcas_cas_t {
    let up = match upstream() {
        Ok(up) => up,
        Err(message) => {
            set_error(error, &message);
            return std::ptr::null_mut();
        }
    };
    let state = &*(options as *const OptionsState);

    let upstream_options = (up.llcas_cas_options_create)();
    if let Some((major, minor)) = state.client_version {
        (up.llcas_cas_options_set_client_version)(upstream_options, major, minor);
    }
    if let Some(path) = &state.ondisk_path {
        (up.llcas_cas_options_set_ondisk_path)(upstream_options, path.as_ptr());
    }
    for (name, value) in &state.options {
        let name_str = name.to_string_lossy();
        // Tuist-specific options are consumed here; everything else is
        // forwarded to the wrapped plugin. `remote-service-path` is also
        // consumed, never forwarded: in the remote-cache configuration the
        // build system passes it to the plugin, but this plugin serves remote
        // reads itself (kura read/write-through) and must not let the wrapped
        // Apple plugin run its own remote choreography against that socket.
        if name_str.starts_with("tuist-") || name_str == "remote-service-path" {
            continue;
        }
        let mut option_error: *mut c_char = std::ptr::null_mut();
        if (up.llcas_cas_options_set_option)(upstream_options, name.as_ptr(), value.as_ptr(), &mut option_error) {
            adopt_error(up, option_error, error);
            (up.llcas_cas_options_dispose)(upstream_options);
            return std::ptr::null_mut();
        }
    }

    let mut create_error: *mut c_char = std::ptr::null_mut();
    let upstream_cas = (up.llcas_cas_create)(upstream_options, &mut create_error);
    (up.llcas_cas_options_dispose)(upstream_options);
    if upstream_cas.is_null() {
        adopt_error(up, create_error, error);
        return std::ptr::null_mut();
    }

    // All remote work goes through the proxy, so there is always one to address:
    // an unset socket falls back to the well-known path rather than disabling
    // remote caching, because the Xcode ⌘B case carries no CLI environment and
    // would otherwise silently build local-only. If nothing is listening there
    // the connect fails per op and we degrade to the local CAS. With no home
    // directory there is no well-known path, and the empty one never connects.
    let socket_path = proxy_socket().unwrap_or_default();
    let proxy = ProxyClient { socket_path };
    // Logged once per CAS create: a build that degrades to local-only (proxy
    // unreachable) is otherwise indistinguishable from a cold cache, since both
    // just emit misses.
    log_line(&format!(
        "cas create: proxy={:?} cas_dir={:?}",
        proxy.socket_path, state.ondisk_path,
    ));
    // The account/project this build's cache belongs to, routed to the proxy.
    // Prefer the `tuist-instance` plugin option (baked into build settings by
    // `tuist generate`, so it reaches every compiler frontend including an Xcode
    // ⌘B build that carries no CLI environment); fall back to the CLI env, then
    // empty (the proxy resolves the instance from its registry).
    let declared_instance = option_value(state, "tuist-instance");
    let proxy_instance = declared_instance.clone().unwrap_or_else(|| {
        match (
            std::env::var("TUIST_CAS_ACCOUNT"),
            std::env::var("TUIST_CAS_PROJECT"),
        ) {
            (Ok(account), Ok(project)) => format!("{account}/{project}"),
            _ => String::new(),
        }
    });
    let cas_dir = state
        .ondisk_path
        .as_ref()
        .and_then(|p| p.to_str().ok())
        .map(std::path::PathBuf::from);
    if let Some(dir) = &cas_dir {
        upstream::record_library(dir, &up.path);
    }
    let store_key = cas_dir
        .as_deref()
        .map(|dir| std::fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf()));
    if let (Some(store), Some(instance)) = (&store_key, &declared_instance) {
        declare_instance(store, instance);
    }
    let state_ptr = Arc::into_raw(Arc::new(CasState {
        up,
        cas: upstream_cas,
        proxy,
        proxy_instance,
        store_key,
        upload: resolve_upload(state),
        local_lookups_stay_local: local_lookups_stay_local(
            option_value(state, "remote-service-path").is_some(),
            proxy_failure::running_in_build_service(),
        ),
        created_at: std::time::Instant::now(),
        cas_dir,
        published: Mutex::new(std::collections::HashSet::new()),
        remote_hits: Mutex::new(std::collections::HashMap::new()),
        known_local: Mutex::new(std::collections::HashSet::new()),
        stats_remote_entry_hits: AtomicU64::new(0),
        stats_remote_misses: AtomicU64::new(0),
        stats_unbacked_local_hits: AtomicU64::new(0),
        stats_poisoned_puts: AtomicU64::new(0),
        stats_deferred_puts: AtomicU64::new(0),
        stats_demand_wait_ms: AtomicU64::new(0),
        stats_client_store: OpStats::default(),
        stats_client_store_bytes: AtomicU64::new(0),
        stats_mat_store: OpStats::default(),
        stats_mat_store_bytes: AtomicU64::new(0),
        stats_local_put_ms: AtomicU64::new(0),
        queries: Arc::new(QueryTracker::default()),
    }));
    state_ptr as llcas_cas_t
}

impl CasState {
    /// The project this handle's requests declare: its own, or else the one
    /// another handle in this process declared for the same store.
    fn instance(&self) -> String {
        if !self.proxy_instance.is_empty() {
            return self.proxy_instance.clone();
        }
        let Some(inherited) = self.store_key.as_deref().and_then(inherited_instance) else {
            return String::new();
        };
        if !LOGGED_INHERITANCE.swap(true, Ordering::Relaxed) {
            log_line(&format!("inherited instance {inherited:?} for {:?}", self.store_key));
        }
        inherited
    }
}

fn spool_dir(state: &CasState) -> Option<std::path::PathBuf> {
    state.cas_dir.as_ref().map(|dir| dir.join("tuist-spool"))
}


/// Writes the publication's write-ahead record. Returns the path the worker
/// deletes after a successful publish.
fn write_publish_record(state: &CasState, record: &PublishRecord) -> Option<std::path::PathBuf> {
    let dir = spool_dir(state)?;
    std::fs::create_dir_all(&dir).ok()?;
    static SPOOL_SEQ: AtomicU64 = AtomicU64::new(0);
    let path = dir.join(format!(
        "{}-{}",
        std::process::id(),
        SPOOL_SEQ.fetch_add(1, Ordering::Relaxed)
    ));
    std::fs::write(&path, record.encode_body()).ok()?;
    Some(path)
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_dispose(cas: llcas_cas_t) {
    if cas.is_null() {
        return;
    }
    let state = Arc::from_raw(cas as *const CasState);
    // A callback may release this or another handle. Waiting from a pool
    // callback can deadlock on itself or on callbacks queued behind it. Each
    // outstanding query retains an Arc, so native disposal is deferred safely.
    if !IN_QUERY_CALLBACK.get() {
        let mut queries = state.queries.pending.lock().unwrap();
        while *queries != 0 {
            queries = state.queries.done.wait(queries).unwrap();
        }
    }
}

impl Drop for CasState {
    fn drop(&mut self) {
        let state = &*self;
        proxy_failure::handle_disposed(state as *const CasState as usize);
        // A summary only: most compiler processes exit without disposing (see the
        // PublishRecord note above), so the per-event lines are the real signal.
        // This does cover the build system's own instance, which issues the gets.
        let unbacked = state.stats_unbacked_local_hits.load(Ordering::Relaxed);
        let poisoned = state.stats_poisoned_puts.load(Ordering::Relaxed);
        if unbacked > 0 || poisoned > 0 {
            log_line(&format!(
                "degraded: unbacked_local_hits={unbacked} poisoned_puts={poisoned}"
            ));
        }
        // Deliberately NOT part of `degraded:`. A deferral is the expected
        // outcome whenever a resolve outruns its materialization, so a cold build
        // defers routinely and reporting that as degradation would train the
        // reader to ignore the line that does mean something. What matters is the
        // trend across builds, not its presence in one.
        let deferred = state.stats_deferred_puts.load(Ordering::Relaxed);
        if deferred > 0 {
            log_line(&format!("deferred_puts={deferred}"));
        }
        // Ingestion counters, logged whether or not this build reached the
        // proxy, so a floor build produces the same accounting as a warm one.
        if state.stats_client_store.count.load(Ordering::Relaxed) > 0
            || state.stats_mat_store.count.load(Ordering::Relaxed) > 0
        {
            log_line(&format!(
                "ingest: cpu={}ms life={}ms client_store {} bytes={} | mat_store {} bytes={} | local_put={}ms",
                process_cpu_ms(),
                state.created_at.elapsed().as_millis(),
                state.stats_client_store.summary(),
                state.stats_client_store_bytes.load(Ordering::Relaxed),
                state.stats_mat_store.summary(),
                state.stats_mat_store_bytes.load(Ordering::Relaxed),
                state.stats_local_put_ms.load(Ordering::Relaxed),
            ));
        }
        unsafe { (state.up.llcas_cas_dispose)(state.cas) };
    }
}


/// Soft cap on the `TUIST_CAS_LOG` file, enforced by truncating it in place.
///
/// Sized to hold a whole build's diagnostics with room to spare. The bulk of the
/// output is the per-process block each compiler frontend writes on dispose (a
/// handful of ~150-byte lines), so even a workspace spawning tens of thousands of
/// frontends lands in the low tens of megabytes, and everything else logged here
/// is an exceptional path plus the proxy's periodic stats line. The per-resolve
/// firehose is the one writer that will roll this over routinely, and it is
/// behind its own `TUIST_CAS_LOG_RESOLVES` flag.
const MAX_LOG_BYTES: u64 = 32 * 1024 * 1024;

/// How many bytes a process appends between size checks, so the bound costs one
/// `metadata` call per this much output rather than one per line.
const LOG_SIZE_CHECK_INTERVAL: u64 = 64 * 1024;

/// Seeded AT the interval so the FIRST line a process writes checks the size, and
/// only then does the counter amortize. Every compiler frontend on the machine is
/// its own writer and most of them never produce 64 KiB, so a counter starting at
/// zero would leave the common case — thousands of short-lived processes, none of
/// them individually chatty — never checking at all, which is unbounded growth
/// spelled differently.
static LOG_BYTES_SINCE_CHECK: AtomicU64 = AtomicU64::new(LOG_SIZE_CHECK_INTERVAL);

/// The CI markers the CLI itself keys on (`Environment.isCI`), matched on
/// presence rather than value, exactly as it does.
const CI_MARKERS: [&str; 3] = ["GITHUB_RUN_ID", "CI", "BUILD_NUMBER"];

fn on_ci() -> bool {
    CI_MARKERS.iter().any(|marker| std::env::var_os(marker).is_some())
}

/// Where the diagnostics go, or `None` to write none.
///
/// An explicitly set `TUIST_CAS_LOG` always wins, and setting it EMPTY is the way
/// to opt out of the CI default below.
fn log_path() -> Option<String> {
    match std::env::var("TUIST_CAS_LOG") {
        Ok(path) => (!path.is_empty()).then_some(path),
        Err(_) => default_log_path(),
    }
}

/// The CI default: the CLI's state directory, and nothing off CI.
///
/// Defaulted HERE rather than exported by the CLI because the frontends this code
/// runs in are reached by more than `tuist build`. A project generated with the
/// cache enabled carries `COMPILATION_CACHE_PLUGIN_PATH` in its build settings, so
/// a workflow that runs `tuist generate` and then drives `xcodebuild` or Fastlane
/// directly loads this plugin from a shell the CLI never touched. Setting the
/// variable on the environment the CLI hands `xcodebuild` would cover only the
/// builds the CLI itself launches, leaving those workflows with the proxy's half of
/// the diagnostics and none of the per-compilation half — worse than the manual
/// path it replaces, since a workflow that exports the variable gets both halves by
/// plain shell inheritance. Same reasoning as `default_proxy_socket`: what a
/// frontend cannot inherit, it resolves.
///
/// Resolution mirrors the CLI's `Environment.stateDirectory` (`XDG_STATE_HOME` when
/// absolute, else `$HOME/.local/state`, then `tuist`) so the file the proxy is
/// pointed at by its launch agent and the file the frontends write are one file.
/// Not created here: a build that reaches this plugin was generated by `tuist`, and
/// every CLI invocation writes its session state into that directory first.
///
/// CI only. On a developer machine the proxy is a long-lived LaunchAgent and this
/// would be state created on every build for a reader who never asked for it; a CI
/// machine is ephemeral and the job bounds it.
fn default_log_path() -> Option<String> {
    if !on_ci() {
        return None;
    }
    let state_directory = match std::env::var("XDG_STATE_HOME") {
        Ok(base) if base.starts_with('/') => base,
        _ => {
            let home = std::env::var("HOME").ok().filter(|home| !home.is_empty())?;
            format!("{home}/.local/state")
        }
    };
    Some(format!("{state_directory}/tuist/cas.log"))
}

pub fn log_line(message: &str) {
    let Some(path) = log_path() else { return };
    use std::io::Write;
    let Ok(mut file) = std::fs::OpenOptions::new().create(true).append(true).open(path) else {
        return;
    };
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0);
    // Formatted into one buffer and written with a single `write_all`, rather than
    // formatted straight into the file: `File` is unbuffered, so writing through
    // the format machinery issues a syscall per fragment and lines from the many
    // processes sharing this path interleave mid-line. It also hands the size
    // check below the byte count for free, with no second look at the file.
    let line = format!("[tuist-cas-plugin t={now} pid={}] {message}\n", std::process::id());
    // Bound checked BEFORE the write, so a line that trips the rollover survives
    // it as the first line of the fresh file rather than being the one thing the
    // truncation takes.
    enforce_log_bound(&file, line.len() as u64);
    let _ = file.write_all(line.as_bytes());
}

/// Keeps the file under `MAX_LOG_BYTES` by truncating it in place, which keeps
/// the RECENT output: the lines that explain a failed build are the last ones, so
/// refusing to write past a ceiling would drop exactly what a reader came for.
///
/// Truncation rather than rename-based rotation because the writers here are the
/// proxy plus a plugin instance inside every compiler frontend on the machine,
/// all on one path. A rename splits them across two inodes — whoever holds the
/// old descriptor keeps appending to a file that is no longer at the path, and a
/// second rotator can unlink it outright — whereas a truncate races only with
/// itself and costs at worst one extra truncation. `O_APPEND` is what makes it
/// safe: every write re-seeks to the current end of the file, so a concurrent
/// writer whose offset was past the truncation point cannot leave a NUL hole.
///
/// Soft rather than exact: the file may run over by whatever the writers produce
/// between checks, which is bounded by the interval and, because each process
/// checks on its first line, small in practice.
fn enforce_log_bound(file: &std::fs::File, about_to_write: u64) {
    if LOG_BYTES_SINCE_CHECK.fetch_add(about_to_write, Ordering::Relaxed) + about_to_write < LOG_SIZE_CHECK_INTERVAL {
        return;
    }
    LOG_BYTES_SINCE_CHECK.store(0, Ordering::Relaxed);
    if file.metadata().map(|metadata| metadata.len()).unwrap_or(0) > MAX_LOG_BYTES {
        let _ = file.set_len(0);
    }
}

// --- Simple forwards -------------------------------------------------------------

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_get_ondisk_size(cas: llcas_cas_t, error: *mut *mut c_char) -> i64 {
    let state = cas_state(cas);
    let Some(get_size) = state.up.llcas_cas_get_ondisk_size else { return -1 };
    let mut upstream_error: *mut c_char = std::ptr::null_mut();
    let result = get_size(state.cas, &mut upstream_error);
    adopt_error(state.up, upstream_error, error);
    result
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_set_ondisk_size_limit(
    cas: llcas_cas_t,
    size_limit: i64,
    error: *mut *mut c_char,
) -> bool {
    let state = cas_state(cas);
    let Some(set_limit) = state.up.llcas_cas_set_ondisk_size_limit else { return false };
    let mut upstream_error: *mut c_char = std::ptr::null_mut();
    let result = set_limit(state.cas, size_limit, &mut upstream_error);
    adopt_error(state.up, upstream_error, error);
    result
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_prune_ondisk_data(cas: llcas_cas_t, error: *mut *mut c_char) -> bool {
    let state = cas_state(cas);
    let Some(prune) = state.up.llcas_cas_prune_ondisk_data else { return false };
    let mut upstream_error: *mut c_char = std::ptr::null_mut();
    let result = prune(state.cas, &mut upstream_error);
    adopt_error(state.up, upstream_error, error);
    // Pruning removed objects from the shared on-disk CAS in place (and a partial
    // prune that then errored may have removed some too). Drop this process's own
    // known-local marks, and tell the per-machine proxy to drop its marks for
    // this path: neither store recreation nor a cached-hit presence check would
    // otherwise notice the removed blobs, so a later resolve could skip
    // re-fetching them and hand back a broken graph. Prune is infrequent, so the
    // occasional re-warm from an over-broad invalidation is cheap.
    state.known_local.lock().unwrap().clear();
    if let Some(cas_dir) = &state.cas_dir {
        let _ = state.proxy.invalidate(&cas_dir.to_string_lossy());
    }
    result
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_get_hash_schema_name(cas: llcas_cas_t) -> *mut c_char {
    let state = cas_state(cas);
    adopt_upstream_string(state.up, (state.up.llcas_cas_get_hash_schema_name)(state.cas))
}

#[no_mangle]
pub unsafe extern "C" fn llcas_digest_parse(
    cas: llcas_cas_t,
    printed_digest: *const c_char,
    bytes: *mut u8,
    bytes_size: usize,
    error: *mut *mut c_char,
) -> u32 {
    let state = cas_state(cas);
    let mut upstream_error: *mut c_char = std::ptr::null_mut();
    let result = (state.up.llcas_digest_parse)(state.cas, printed_digest, bytes, bytes_size, &mut upstream_error);
    adopt_error(state.up, upstream_error, error);
    result
}

#[no_mangle]
pub unsafe extern "C" fn llcas_digest_print(
    cas: llcas_cas_t,
    digest: llcas_digest_t,
    printed_id: *mut *mut c_char,
    error: *mut *mut c_char,
) -> bool {
    let state = cas_state(cas);
    let mut upstream_printed: *mut c_char = std::ptr::null_mut();
    let mut upstream_error: *mut c_char = std::ptr::null_mut();
    let failed = (state.up.llcas_digest_print)(state.cas, digest, &mut upstream_printed, &mut upstream_error);
    if !printed_id.is_null() {
        *printed_id = adopt_upstream_string(state.up, upstream_printed);
    } else if !upstream_printed.is_null() {
        (state.up.llcas_string_dispose)(upstream_printed);
    }
    adopt_error(state.up, upstream_error, error);
    failed
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_get_objectid(
    cas: llcas_cas_t,
    digest: llcas_digest_t,
    p_id: *mut llcas_objectid_t,
    error: *mut *mut c_char,
) -> bool {
    let state = cas_state(cas);
    let mut upstream_error: *mut c_char = std::ptr::null_mut();
    let failed = (state.up.llcas_cas_get_objectid)(state.cas, digest, p_id, &mut upstream_error);
    adopt_error(state.up, upstream_error, error);
    failed
}

#[no_mangle]
pub unsafe extern "C" fn llcas_objectid_get_digest(cas: llcas_cas_t, id: llcas_objectid_t) -> llcas_digest_t {
    let state = cas_state(cas);
    (state.up.llcas_objectid_get_digest)(state.cas, id)
}

#[no_mangle]
pub unsafe extern "C" fn llcas_loaded_object_get_data(
    cas: llcas_cas_t,
    object: llcas_loaded_object_t,
) -> llcas_data_t {
    let state = cas_state(cas);
    (state.up.llcas_loaded_object_get_data)(state.cas, object)
}

#[no_mangle]
pub unsafe extern "C" fn llcas_loaded_object_get_refs(
    cas: llcas_cas_t,
    object: llcas_loaded_object_t,
) -> llcas_object_refs_t {
    let state = cas_state(cas);
    (state.up.llcas_loaded_object_get_refs)(state.cas, object)
}

#[no_mangle]
pub unsafe extern "C" fn llcas_object_refs_get_count(cas: llcas_cas_t, refs: llcas_object_refs_t) -> usize {
    let state = cas_state(cas);
    (state.up.llcas_object_refs_get_count)(state.cas, refs)
}

#[no_mangle]
pub unsafe extern "C" fn llcas_object_refs_get_id(
    cas: llcas_cas_t,
    refs: llcas_object_refs_t,
    index: usize,
) -> llcas_objectid_t {
    let state = cas_state(cas);
    (state.up.llcas_object_refs_get_id)(state.cas, refs, index)
}

#[no_mangle]
pub unsafe extern "C" fn llcas_loaded_object_export_data_to_filepath(
    cas: llcas_cas_t,
    object: llcas_loaded_object_t,
    filepath: *const c_char,
    error: *mut *mut c_char,
) -> bool {
    let state = cas_state(cas);
    if let Some(export) = state.up.llcas_loaded_object_export_data_to_filepath {
        let mut upstream_error: *mut c_char = std::ptr::null_mut();
        let failed = export(state.cas, object, filepath, &mut upstream_error);
        adopt_error(state.up, upstream_error, error);
        return failed;
    }
    let data = (state.up.llcas_loaded_object_get_data)(state.cas, object);
    let payload = std::slice::from_raw_parts(data.data as *const u8, data.size);
    let path = CStr::from_ptr(filepath).to_string_lossy().into_owned();
    match std::fs::write(&path, payload) {
        Ok(()) => false,
        Err(write_error) => {
            set_error(error, &format!("tuist-cas-plugin: failed to write {path}: {write_error}"));
            true
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_contains_object(
    cas: llcas_cas_t,
    id: llcas_objectid_t,
    globally: bool,
    error: *mut *mut c_char,
) -> llcas_lookup_result_t {
    let state = cas_state(cas);
    let mut upstream_error: *mut c_char = std::ptr::null_mut();
    let result = (state.up.llcas_cas_contains_object)(state.cas, id, globally, &mut upstream_error);
    adopt_error(state.up, upstream_error, error);
    object_lookup_failure_as_not_found(result, error)
}

// --- Read-through: object loads -----------------------------------------------

/// Printed form (`0~...`), so a log line can be matched against the
/// `missing object '0~...'` a build reports.
unsafe fn printed_digest(state: &CasState, id: llcas_objectid_t) -> String {
    let digest = (state.up.llcas_objectid_get_digest)(state.cas, id);
    state.up.print_digest(state.cas, digest)
        .unwrap_or_else(|| hex(&digest_bytes(state, id)))
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

unsafe fn digest_bytes(state: &CasState, id: llcas_objectid_t) -> Vec<u8> {
    let digest = (state.up.llcas_objectid_get_digest)(state.cas, id);
    if digest.data.is_null() || digest.size == 0 {
        return Vec::new();
    }
    std::slice::from_raw_parts(digest.data, digest.size).to_vec()
}


unsafe fn load_object_impl(
    state: &CasState,
    id: llcas_objectid_t,
    loaded: *mut llcas_loaded_object_t,
    error: *mut *mut c_char,
) -> llcas_lookup_result_t {
    let mut upstream_error: *mut c_char = std::ptr::null_mut();
    let result = (state.up.llcas_cas_load_object)(state.cas, id, loaded, &mut upstream_error);
    // Proxy mode answers action-cache gets BEFORE the value graph finishes
    // materializing (the caller of a get is swift-build's serial task-setup
    // path, which must never wait on a graph fetch). The load path — which
    // runs on parallel compiler worker threads — is where a not-yet-stored
    // node is produced: FETCH_OBJECT blocks until the proxy has it (present,
    // mid-materialization, or fetched on demand), then the local load retries.
    if result == LLCAS_LOOKUP_RESULT_NOTFOUND {
        let digest = (state.up.llcas_objectid_get_digest)(state.cas, id);
        let digest = std::slice::from_raw_parts(digest.data, digest.size);
        let cas_path = state
            .cas_dir
            .as_ref()
            .map(|dir| dir.to_string_lossy().into_owned())
            .unwrap_or_default();
        match state.proxy.fetch_object(&cas_path, &state.instance(), digest) {
            Ok(true) => {
                if !upstream_error.is_null() {
                    (state.up.llcas_string_dispose)(upstream_error);
                }
                upstream_error = std::ptr::null_mut();
                let retried =
                    (state.up.llcas_cas_load_object)(state.cas, id, loaded, &mut upstream_error);
                adopt_error(state.up, upstream_error, error);
                return retried;
            }
            // The PROXY cannot produce it: not present, not pending, and not
            // nameable from the snapshot's node table. Not the same as gone —
            // kura may still hold the blob under a key we cannot name, which is
            // what a resolve recovers and this cannot. Clang fails the build
            // here. Correlate with the unbacked-hit line: a digest logged here
            // that no such line names is an interior node, invisible to the
            // root probe.
            Ok(false) => {
                log_line(&format!(
                    "proxy fetch_object could not produce {}",
                    printed_digest(state, id)
                ));
            }
            Err(message) => {
                log_line(&format!("proxy fetch_object error: {message}"));
            }
        }
    }
    adopt_error(state.up, upstream_error, error);
    result
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_load_object(
    cas: llcas_cas_t,
    id: llcas_objectid_t,
    loaded: *mut llcas_loaded_object_t,
    error: *mut *mut c_char,
) -> llcas_lookup_result_t {
    let state = cas_state(cas);
    let result = ffi_guard(error, LLCAS_LOOKUP_RESULT_ERROR, "tuist-cas-plugin: panic during load", || {
        load_object_impl(state, id, loaded, error)
    });
    object_lookup_failure_as_not_found(result, error)
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_load_object_async(
    cas: llcas_cas_t,
    id: llcas_objectid_t,
    ctx_cb: *mut c_void,
    callback: llcas_cas_load_object_cb,
    cancel_tok: *mut llcas_cancellable_t,
) {
    let state = cas_state(cas);

    // Fast path: local hit answers synchronously without a thread hop.
    let mut loaded = llcas_loaded_object_t { opaque: 0 };
    let mut probe_error: *mut c_char = std::ptr::null_mut();
    let result = (state.up.llcas_cas_load_object)(state.cas, id, &mut loaded, &mut probe_error);
    if result != LLCAS_LOOKUP_RESULT_NOTFOUND {
        let _ = ours_cancel_token(cancel_tok);
        let mut error: *mut c_char = std::ptr::null_mut();
        adopt_error(state.up, probe_error, &mut error);
        let result = object_lookup_failure_as_not_found(result, &mut error);
        callback(ctx_cb, result, loaded, error);
        return;
    }
    if !probe_error.is_null() {
        (state.up.llcas_string_dispose)(probe_error);
    }

    let _ = ours_cancel_token(cancel_tok);
    // Answered on the caller's thread: the demand fetch is a few ms against a
    // near cache, and a thread hop only adds scheduling latency to a build
    // pipeline that measures as mostly serial. The callback must fire exactly
    // once even if the impl panics, or the build system waits forever.
    let mut loaded = llcas_loaded_object_t { opaque: 0 };
    let mut error: *mut c_char = std::ptr::null_mut();
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        load_object_impl(state, id, &mut loaded, &mut error)
    }))
    .unwrap_or_else(|_| {
        set_error(&mut error, "tuist-cas-plugin: panic during load");
        LLCAS_LOOKUP_RESULT_ERROR
    });
    let result = object_lookup_failure_as_not_found(result, &mut error);
    callback(ctx_cb, result, loaded, error);
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_store_object(
    cas: llcas_cas_t,
    data: llcas_data_t,
    refs: *const llcas_objectid_t,
    refs_count: usize,
    p_id: *mut llcas_objectid_t,
    error: *mut *mut c_char,
) -> bool {
    let state = cas_state(cas);
    let started = std::time::Instant::now();
    let mut upstream_error: *mut c_char = std::ptr::null_mut();
    let failed = (state.up.llcas_cas_store_object)(state.cas, data, refs, refs_count, p_id, &mut upstream_error);
    adopt_error(state.up, upstream_error, error);
    state.stats_client_store.record(started.elapsed());
    state.stats_client_store_bytes.fetch_add(data.size as u64, Ordering::Relaxed);
    failed
}

#[no_mangle]
pub unsafe extern "C" fn llcas_cas_store_from_filepath(
    cas: llcas_cas_t,
    filepath: *const c_char,
    p_id: *mut llcas_objectid_t,
    error: *mut *mut c_char,
) -> bool {
    let state = cas_state(cas);
    let failed = if let Some(store_from_filepath) = state.up.llcas_cas_store_from_filepath {
        let mut upstream_error: *mut c_char = std::ptr::null_mut();
        let failed = store_from_filepath(state.cas, filepath, p_id, &mut upstream_error);
        adopt_error(state.up, upstream_error, error);
        failed
    } else {
        let path = CStr::from_ptr(filepath).to_string_lossy().into_owned();
        match std::fs::read(&path) {
            Ok(contents) => {
                let data = llcas_data_t { data: contents.as_ptr() as *const c_void, size: contents.len() };
                let mut upstream_error: *mut c_char = std::ptr::null_mut();
                let failed =
                    (state.up.llcas_cas_store_object)(state.cas, data, std::ptr::null(), 0, p_id, &mut upstream_error);
                adopt_error(state.up, upstream_error, error);
                failed
            }
            Err(read_error) => {
                set_error(error, &format!("tuist-cas-plugin: failed to read {path}: {read_error}"));
                true
            }
        }
    };
    failed
}

// --- Read/write-through: action cache -------------------------------------------

unsafe fn actioncache_get_impl(
    state: &CasState,
    key: &[u8],
    globally: bool,
    p_value: *mut llcas_objectid_t,
    error: *mut *mut c_char,
) -> llcas_lookup_result_t {
    let key_digest = llcas_digest_t { data: key.as_ptr(), size: key.len() };
    let result = verified_local_get(state, key_digest, globally, p_value, error);
    if result != LLCAS_LOOKUP_RESULT_NOTFOUND {
        return result;
    }
    if !globally && state.local_lookups_stay_local {
        return LLCAS_LOOKUP_RESULT_NOTFOUND;
    }

    actioncache_get_remote(state, key, globally, p_value, error)
}

unsafe fn actioncache_get_remote(
    state: &CasState,
    key: &[u8],
    globally: bool,
    p_value: *mut llcas_objectid_t,
    error: *mut *mut c_char,
) -> llcas_lookup_result_t {
    let key_digest = llcas_digest_t { data: key.as_ptr(), size: key.len() };
    let _demand_guard = DemandWaitGuard { state, started: std::time::Instant::now() };
    let client = &state.proxy;
    let cas_path = state
        .cas_dir
        .as_ref()
        .map(|dir| dir.to_string_lossy().into_owned())
        .unwrap_or_default();
    match client.resolve(&cas_path, &state.instance(), key) {
        Ok(Resolution::Hit(value_digest)) => {
            proxy_failure::proxy_answered();
            let value_digest_t =
                llcas_digest_t { data: value_digest.as_ptr(), size: value_digest.len() };
            let mut value_id = llcas_objectid_t { opaque: 0 };
            let mut id_error: *mut c_char = std::ptr::null_mut();
            if (state.up.llcas_cas_get_objectid)(state.cas, value_digest_t, &mut value_id, &mut id_error) {
                adopt_error(state.up, id_error, error);
                return LLCAS_LOOKUP_RESULT_ERROR;
            }
            // A remote association is only a candidate until materialization
            // publishes its root over a complete, verified local graph. Fetch
            // instructions cannot promise availability: a recipe and its whole
            // download fallback can both lose the same chunk. Clang cannot
            // recover from that loss once we have advertised a compiler hit.
            // Xcode's task-setup probes are local-only; its separate network
            // query tasks ask globally. Only the latter may wait for the graph.
            // A failed global restore remains a miss, before Clang commits to
            // replay. The proxy withholds the root until every child is ready.
            if globally && !value_graph_is_available(state, value_id) {
                if let Err(message) =
                    client.prepare_action(&cas_path, &state.instance(), &value_digest)
                {
                    log_line(&format!("proxy graph preparation failed: {message}"));
                    if report_proxy_failure(state, globally, &message, error) {
                        return LLCAS_LOOKUP_RESULT_ERROR;
                    }
                }
            }
            if !value_graph_is_available(state, value_id) {
                state.stats_deferred_puts.fetch_add(1, Ordering::Relaxed);
                state.stats_remote_misses.fetch_add(1, Ordering::Relaxed);
                return LLCAS_LOOKUP_RESULT_NOTFOUND;
            }
            state.stats_remote_entry_hits.fetch_add(1, Ordering::Relaxed);
            // Only actual hits suppress publication. A miss above may compile
            // this same value and must be allowed to repair the remote cache.
            state.remote_hits.lock().unwrap().insert(key.to_vec(), value_digest);
            {
                let mut put_error: *mut c_char = std::ptr::null_mut();
                if (state.up.llcas_actioncache_put_for_digest)(state.cas, key_digest, value_id, false, &mut put_error) {
                    // Reachable BECAUSE of the verification: a stale association sends
                    // its key here and the remote may answer a different digest, which
                    // the store then refuses to cache. The resolve itself succeeded, so
                    // failing would trade `missing object` for `cache poisoned`.
                    let message = take_upstream_error(state.up, put_error);
                    if adopt_put_failure(state, &message, error) {
                        return LLCAS_LOOKUP_RESULT_ERROR;
                    }
                }
            }
            if !p_value.is_null() {
                *p_value = value_id;
            }
            return LLCAS_LOOKUP_RESULT_SUCCESS;
        }
        Ok(Resolution::Miss) => {
            proxy_failure::proxy_answered();
            state.stats_remote_misses.fetch_add(1, Ordering::Relaxed);
            return LLCAS_LOOKUP_RESULT_NOTFOUND;
        }
        Err(message) => {
            state.stats_remote_misses.fetch_add(1, Ordering::Relaxed);
            log_line(&format!("proxy resolve error: {message}"));
            if report_proxy_failure(state, globally, &message, error) {
                return LLCAS_LOOKUP_RESULT_ERROR;
            }
            return LLCAS_LOOKUP_RESULT_NOTFOUND;
        }
    }
}

/// A failed proxy request degrades to a miss, the same answer a cold cache gives. The one
/// lookup `proxy_failure` lets report it returns a cache error instead, which swift-build
/// shows as a warning; every other failure stays a miss.
unsafe fn report_proxy_failure(
    state: &CasState,
    globally: bool,
    message: &str,
    error: *mut *mut c_char,
) -> bool {
    if !proxy_failure::should_report(globally, state as *const CasState as usize) {
        return false;
    }
    set_error(error, &proxy_failure::message(&state.proxy.socket_path, message));
    true
}

/// Validate the local closure without consulting the remote. Root containment
/// alone accepts graphs written incompletely by older proxies. Do not memoize a
/// positive result: another process can rotate the shared store between gets.
unsafe fn value_graph_is_available(state: &CasState, value: llcas_objectid_t) -> bool {
    local_graph_is_available(state.up, state.cas, value)
}

/// The ids and loaded references must belong to the same live CAS handle.
unsafe fn local_graph_is_available(
    up: &Upstream,
    cas: llcas_cas_t,
    root: llcas_objectid_t,
) -> bool {
    const MAX_NODES: usize = 100_000;
    let mut visited = std::collections::HashSet::new();
    let mut pending = vec![root];
    while let Some(id) = pending.pop() {
        if !visited.insert(id.opaque) {
            continue;
        }
        if visited.len() > MAX_NODES {
            return false;
        }
        let mut loaded = llcas_loaded_object_t { opaque: 0 };
        let mut error = std::ptr::null_mut();
        let result = (up.llcas_cas_load_object)(cas, id, &mut loaded, &mut error);
        if !error.is_null() {
            (up.llcas_string_dispose)(error);
        }
        if result != LLCAS_LOOKUP_RESULT_SUCCESS {
            return false;
        }
        let refs = (up.llcas_loaded_object_get_refs)(cas, loaded);
        let count = (up.llcas_object_refs_get_count)(cas, refs);
        if count > MAX_NODES.saturating_sub(pending.len()) {
            return false;
        }
        for index in 0..count {
            pending.push((up.llcas_object_refs_get_id)(cas, refs, index));
        }
    }
    true
}

/// The upstream local lookup, with a hit verified before it is served.
///
/// A local association does NOT imply its value graph is present — a prune can
/// strand it — and nothing can retract it once it dangles (the ABI has no delete;
/// a re-put with a different value is refused). Serving one hands the compiler an
/// id that names nothing, permanently, because the local hit is what shadows the
/// remote on every later get. Full account in AGENTS.md; tuist/tuist#12245.
///
/// The write-side invariants keep this guard from being the only defense: an
/// association is recorded only once its closure is present, and materialization
/// publishes a root only over a complete closure. This still runs, because a
/// prune remains an author no writer controls.
///
/// So an unverifiable hit is reported as NOTFOUND and the caller's remote path
/// takes over, which is also what repairs it.
unsafe fn verified_local_get(
    state: &CasState,
    key_digest: llcas_digest_t,
    globally: bool,
    p_value: *mut llcas_objectid_t,
    error: *mut *mut c_char,
) -> llcas_lookup_result_t {
    // Every path must leave the slot defined: a client that passes an uninitialised
    // `char **error` and reads it on SUCCESS must not see an indeterminate pointer.
    if !error.is_null() {
        *error = std::ptr::null_mut();
    }
    // Never the caller's slot: `p_value` is nullable and the verification needs
    // an id to probe. Apple's plugin dereferences the pointer it is handed.
    let mut value = llcas_objectid_t { opaque: 0 };
    let mut upstream_error: *mut c_char = std::ptr::null_mut();
    let result =
        (state.up.llcas_actioncache_get_for_digest)(state.cas, key_digest, &mut value, globally, &mut upstream_error);
    if result == LLCAS_LOOKUP_RESULT_ERROR {
        adopt_error(state.up, upstream_error, error);
        return result;
    }
    if !upstream_error.is_null() {
        (state.up.llcas_string_dispose)(upstream_error);
    }
    if result != LLCAS_LOOKUP_RESULT_SUCCESS {
        return result;
    }
    if !value_graph_is_available(state, value) {
        state.stats_unbacked_local_hits.fetch_add(1, Ordering::Relaxed);
        log_line(&format!(
            "unbacked local hit, falling through to the remote: value={}",
            printed_digest(state, value)
        ));
        return LLCAS_LOOKUP_RESULT_NOTFOUND;
    }
    if !p_value.is_null() {
        *p_value = value;
    }
    LLCAS_LOOKUP_RESULT_SUCCESS
}

/// Whether a put failure is the store declining to CHANGE an existing
/// association, rather than a real storage error.
///
/// An association is immutable for the life of the store generation, and the
/// verification above drives recompiles on exactly the stale keys, so a
/// non-reproducible recompile reaches this often. Surfacing it would only trade a
/// `missing object` build failure for a `cache poisoned` one.
///
/// Matched on the message because the ABI reports every put failure identically.
/// Apple's wording is not a contract, so `adopt_put_failure` logs EVERY failure and
/// a missed variant shows up in TUIST_CAS_LOG rather than failing a build. Both
/// words are required: a false positive also publishes the value remotely. Two
/// substrings, not the exact phrase, to survive rewording.
fn is_cache_poisoned(message: &str) -> bool {
    let message = message.to_ascii_lowercase();
    message.contains("poison") && message.contains("cache")
}

/// A refused association is not fatal: the store keeps what it already had and the
/// caller carries on.
unsafe fn adopt_put_failure(state: &CasState, message: &str, error: *mut *mut c_char) -> bool {
    log_line(&format!("actioncache put failed: {message}"));
    if is_cache_poisoned(message) {
        state.stats_poisoned_puts.fetch_add(1, Ordering::Relaxed);
        // Reported as a success, so the slot must not be left carrying an error.
        if !error.is_null() {
            *error = std::ptr::null_mut();
        }
        return false;
    }
    set_error(error, message);
    true
}

#[no_mangle]
pub unsafe extern "C" fn llcas_actioncache_get_for_digest(
    cas: llcas_cas_t,
    key: llcas_digest_t,
    p_value: *mut llcas_objectid_t,
    globally: bool,
    error: *mut *mut c_char,
) -> llcas_lookup_result_t {
    let state = cas_state(cas);
    let key = std::slice::from_raw_parts(key.data, key.size).to_vec();
    ffi_guard(error, LLCAS_LOOKUP_RESULT_ERROR, "tuist-cas-plugin: panic during cache query", || {
        actioncache_get_impl(state, &key, globally, p_value, error)
    })
}

#[no_mangle]
pub unsafe extern "C" fn llcas_actioncache_get_for_digest_async(
    cas: llcas_cas_t,
    key: llcas_digest_t,
    globally: bool,
    ctx_cb: *mut c_void,
    callback: llcas_actioncache_get_cb,
    cancel_tok: *mut llcas_cancellable_t,
) {
    let state = cas_state(cas);
    let key_bytes = std::slice::from_raw_parts(key.data, key.size).to_vec();
    let cancelled = ours_cancel_token(cancel_tok);

    let mut value = llcas_objectid_t { opaque: 0 };
    let mut error: *mut c_char = std::ptr::null_mut();
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if globally {
            verified_local_get(state, key, globally, &mut value, &mut error)
        } else {
            actioncache_get_impl(state, &key_bytes, globally, &mut value, &mut error)
        }
    }))
    .unwrap_or_else(|_| {
        set_error(&mut error, "tuist-cas-plugin: panic during cache query");
        LLCAS_LOOKUP_RESULT_ERROR
    });
    if globally && result == LLCAS_LOOKUP_RESULT_NOTFOUND {
        // Copy borrowed inputs and retain the native store through the callback.
        *state.queries.pending.lock().unwrap() += 1;
        let queries = Arc::clone(&state.queries);
        let state_ptr = state as *const CasState as usize;
        Arc::increment_strong_count(state_ptr as *const CasState);
        let ctx = ctx_cb as usize;
        let job: QueryJob = Box::new(move || {
            // Drop the native-store owner BEFORE waking an ordinary disposer.
            // The independent tracker outlives the store even when a callback
            // has already released the handle's original ownership.
            let _completion = QueryCompletion(queries);
            let state = Arc::from_raw(state_ptr as *const CasState);
            let mut value = llcas_objectid_t { opaque: 0 };
            let mut error = std::ptr::null_mut();
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                if cancelled.load(Ordering::Relaxed) {
                    log_line("async query cancelled before remote lookup");
                    LLCAS_LOOKUP_RESULT_NOTFOUND
                } else {
                    actioncache_get_remote(&state, &key_bytes, true, &mut value, &mut error)
                }
            }))
            .unwrap_or_else(|_| {
                set_error(&mut error, "tuist-cas-plugin: panic during cache query");
                LLCAS_LOOKUP_RESULT_ERROR
            });
            // Cancellation may arrive while a bounded proxy request is active.
            // Complete exactly once, but do not advertise its result as a hit.
            let result = if cancelled.load(Ordering::Relaxed) {
                log_line("async query cancelled before completion");
                llcas_string_dispose(error);
                error = std::ptr::null_mut();
                value = llcas_objectid_t { opaque: 0 };
                LLCAS_LOOKUP_RESULT_NOTFOUND
            } else {
                result
            };
            let _callback = QueryCallback::enter();
            callback(ctx as *mut c_void, result, value, error);
        });
        if let Err(job) = dispatch_query(job) {
            // Preserve hits under bursts without growing the queue or spawning
            // unbounded workers. The ABI permits synchronous completion; this
            // exceptional path pays the bounded lookup on the caller instead.
            log_line("async query dispatch refused; running on caller");
            job();
        }
        return;
    }
    callback(ctx_cb, result, value, error);
}

unsafe fn actioncache_put_remote(state: &CasState, key: &[u8], value: llcas_objectid_t) {
    if state.upload {
        let value_digest = digest_bytes(state, value);
        // This exact association was served FROM the remote earlier in this
        // process (see actioncache_get_impl): publishing it back is pure churn.
        // A put with a DIFFERENT value for the same key still goes through.
        if state.remote_hits.lock().unwrap().get(key) == Some(&value_digest) {
            return;
        }
        if !state
            .published
            .lock()
            .unwrap()
            .insert((key.to_vec(), value_digest.clone()))
        {
            return;
        }
        let record = PublishRecord { key: key.to_vec(), value_digest, spool_path: None };
        if let Some(path) = write_publish_record(state, &record) {
            let cas_path = state
                .cas_dir
                .as_ref()
                .map(|dir| dir.to_string_lossy().into_owned())
                .unwrap_or_default();
            let record_path = path.to_string_lossy();
            // Uploads run in the proxy, including on CI. Ephemeral stores must
            // be drained before teardown to finish any outstanding publications.
            // Failure is fine: the record survives for the proxy sweep.
            let _ = state.proxy.publish(&cas_path, &state.instance(), &record_path);
        }
        return;
    }
}



#[no_mangle]
pub unsafe extern "C" fn llcas_actioncache_put_for_digest(
    cas: llcas_cas_t,
    key: llcas_digest_t,
    value: llcas_objectid_t,
    globally: bool,
    error: *mut *mut c_char,
) -> bool {
    let state = cas_state(cas);
    let mut upstream_error: *mut c_char = std::ptr::null_mut();
    let rejected = (state.up.llcas_actioncache_put_for_digest)(state.cas, key, value, globally, &mut upstream_error);
    let failed = if rejected {
        let message = take_upstream_error(state.up, upstream_error);
        adopt_put_failure(state, &message, error)
    } else {
        adopt_error(state.up, upstream_error, error);
        false
    };
    if !failed {
        let key = std::slice::from_raw_parts(key.data, key.size).to_vec();
        // Best-effort remote publish: a panic here must neither fail the
        // already-succeeded local put nor unwind across the extern "C" boundary.
        // A downgraded poisoned put publishes too, deliberately: the local
        // association can never be changed, so the remote becomes the healed truth
        // that later builds resolve to.
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            actioncache_put_remote(state, &key, value)
        }));
    }
    failed
}

#[no_mangle]
pub unsafe extern "C" fn llcas_actioncache_put_for_digest_async(
    cas: llcas_cas_t,
    key: llcas_digest_t,
    value: llcas_objectid_t,
    globally: bool,
    ctx_cb: *mut c_void,
    callback: llcas_actioncache_put_cb,
    cancel_tok: *mut llcas_cancellable_t,
) {
    let state = cas_state(cas);
    let _ = ours_cancel_token(cancel_tok);
    let mut upstream_error: *mut c_char = std::ptr::null_mut();
    let rejected = (state.up.llcas_actioncache_put_for_digest)(state.cas, key, value, globally, &mut upstream_error);
    let mut error: *mut c_char = std::ptr::null_mut();
    let failed = if rejected {
        let message = take_upstream_error(state.up, upstream_error);
        adopt_put_failure(state, &message, &mut error)
    } else {
        adopt_error(state.up, upstream_error, &mut error);
        false
    };
    if !failed {
        let key = std::slice::from_raw_parts(key.data, key.size).to_vec();
        // Best-effort remote publish: swallow panics so they cannot fail the
        // local put or unwind across the extern "C" boundary.
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            actioncache_put_remote(state, &key, value)
        }));
    }
    callback(ctx_cb, failed, error);
}

#[cfg(test)]
mod tests {
    use super::*;

    // Another local user could bind a socket in a shared directory such as
    // `/tmp` before the proxy does, and answer every build's cache lookups.
    // Run in a child so the test never edits this process's environment.
    #[test]
    fn without_home_the_proxy_socket_stays_in_the_users_own_home() {
        const CHILD: &str = "TUIST_CAS_TEST_PRINT_PROXY_SOCKET";
        if std::env::var_os(CHILD).is_some() {
            println!("socket={:?}", default_proxy_socket());
            return;
        }
        let expected =
            passwd_home().map(|home| format!("{home}/.local/state/tuist/cas-proxy.sock"));
        // Every macOS user has a directory-services record, so a lookup that finds
        // none is broken and would leave an Xcode build without HOME local-only.
        #[cfg(target_os = "macos")]
        assert!(expected.is_some(), "no passwd home for this user");
        for home in [None, Some("")] {
            let mut command = std::process::Command::new(std::env::current_exe().unwrap());
            command
                .args([
                    "--exact",
                    "tests::without_home_the_proxy_socket_stays_in_the_users_own_home",
                    "--nocapture",
                    "--test-threads=1",
                ])
                .env(CHILD, "1")
                .env_remove("TUIST_CAS_PROXY_SOCKET");
            match home {
                Some(home) => command.env("HOME", home),
                None => command.env_remove("HOME"),
            };
            let output = command.output().expect("run child");
            assert!(output.status.success(), "{output:?}");
            let stdout = String::from_utf8_lossy(&output.stdout);
            assert!(
                stdout.contains(&format!("socket={expected:?}")),
                "HOME={home:?}: expected {expected:?}, child printed:\n{stdout}"
            );
            assert!(!stdout.contains("\"/tmp/"), "HOME={home:?}: {stdout}");
        }
        // A set HOME still decides, so the CLI, launchd and Xcode agree on it.
        let output = std::process::Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "tests::without_home_the_proxy_socket_stays_in_the_users_own_home",
                "--nocapture",
            ])
            .env(CHILD, "1")
            .env("HOME", "/Users/someone")
            .output()
            .expect("run child");
        assert!(
            String::from_utf8_lossy(&output.stdout)
                .contains("socket=Some(\"/Users/someone/.local/state/tuist/cas-proxy.sock\")"),
            "{output:?}"
        );
    }

    // tests/unbacked_local_hit.rs covers the behaviour end to end against Apple's
    // plugin. What it cannot reach is the other branch: a real storage error must
    // stay a failure, or the downgrade would swallow every problem the store hits.
    #[test]
    fn only_a_refused_association_counts_as_poisoning() {
        // The wording observed on Xcode 26.3, plus rewordings it should survive.
        assert!(is_cache_poisoned("ERROR : cache poisoned"));
        assert!(is_cache_poisoned("Cache Poisoned"));
        assert!(is_cache_poisoned("the cache is poisoned"));

        assert!(!is_cache_poisoned(""));
        assert!(!is_cache_poisoned("No space left on device"));
        assert!(!is_cache_poisoned("failed to open the action cache"));
        assert!(!is_cache_poisoned("poisoned lock in the object store"));
    }

    #[test]
    fn local_only_lookups_stay_local_in_the_build_service_and_on_build_system_handles() {
        assert!(local_lookups_stay_local(true, true));
        assert!(
            local_lookups_stay_local(false, true),
            "the Swift driver's handle in the build service has no remote-service-path"
        );
        assert!(local_lookups_stay_local(true, false));
        assert!(
            !local_lookups_stay_local(false, false),
            "a compiler frontend without the option still reads through"
        );
    }

    /// The build system's own handles get `remote-service-path` and no other
    /// option, so a project can name itself to them in its query.
    #[test]
    fn a_tuist_option_not_passed_on_its_own_is_read_from_the_remote_service_path() {
        let options = |pairs: &[(&str, &str)]| OptionsState {
            ondisk_path: None,
            client_version: None,
            options: pairs
                .iter()
                .map(|(name, value)| (CString::new(*name).unwrap(), CString::new(*value).unwrap()))
                .collect(),
        };
        let build_system = options(&[(
            "remote-service-path",
            "/Users/me/.local/state/tuist/cas-proxy.sock?tuist-instance=acme/app&tuist-upload=false",
        )]);
        assert_eq!(
            option_value(&build_system, "tuist-instance").as_deref(),
            Some("acme/app")
        );
        assert!(!resolve_upload(&build_system));
        assert_eq!(option_value(&build_system, "tuist-other"), None);

        let frontend = options(&[
            ("tuist-instance", "acme/declared"),
            ("remote-service-path", "/s.sock?tuist-instance=acme/app"),
        ]);
        assert_eq!(
            option_value(&frontend, "tuist-instance").as_deref(),
            Some("acme/declared"),
            "an option passed on its own wins"
        );

        let older_project = options(&[("remote-service-path", "/s.sock")]);
        assert_eq!(option_value(&older_project, "tuist-instance"), None);
        assert_eq!(
            option_value(
                &options(&[("remote-service-path", "/s.sock?tuist-instance=")]),
                "tuist-instance"
            ),
            None,
            "an empty value is no value"
        );
    }

    #[test]
    fn a_store_inherits_the_project_one_handle_declared_unless_two_disagree() {
        let store = std::path::Path::new("/tmp/inherit-test/one/CompilationCache.noindex/plugin");
        let other = std::path::Path::new("/tmp/inherit-test/two/CompilationCache.noindex/plugin");
        assert_eq!(inherited_instance(store), None, "nothing declared yet");

        declare_instance(store, "acme/alpha");
        declare_instance(store, "acme/alpha");
        assert_eq!(inherited_instance(store).as_deref(), Some("acme/alpha"));
        assert_eq!(inherited_instance(other), None, "another store inherits nothing");

        declare_instance(store, "acme/beta");
        assert_eq!(inherited_instance(store), None, "two projects on one store: no guess");
        declare_instance(store, "acme/alpha");
        assert_eq!(inherited_instance(store), None, "a conflict stays a conflict");
    }

    // tests/client_errors.rs drives the load paths through Apple's plugin. Its
    // containment check answers an unknown object as not found rather than
    // failing, so the error branch shared with `llcas_cas_contains_object` is
    // pinned here.
    #[test]
    fn a_failed_object_lookup_is_answered_as_not_found_without_an_error() {
        unsafe {
            let mut error = own_string("unaligned file offset at 0x1");
            assert_eq!(
                object_lookup_failure_as_not_found(LLCAS_LOOKUP_RESULT_ERROR, &mut error),
                LLCAS_LOOKUP_RESULT_NOTFOUND
            );
            assert!(error.is_null(), "a not-found answer carries no error");

            assert_eq!(
                object_lookup_failure_as_not_found(LLCAS_LOOKUP_RESULT_ERROR, std::ptr::null_mut()),
                LLCAS_LOOKUP_RESULT_NOTFOUND
            );

            let mut untouched: *mut c_char = std::ptr::null_mut();
            for result in [LLCAS_LOOKUP_RESULT_SUCCESS, LLCAS_LOOKUP_RESULT_NOTFOUND] {
                assert_eq!(object_lookup_failure_as_not_found(result, &mut untouched), result);
                assert!(untouched.is_null());
            }
        }
    }

}
