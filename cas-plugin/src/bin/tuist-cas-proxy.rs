//! Per-machine cache proxy. See proxy.rs for the architecture.
//!
//! The proxy is not bound to a single project: it multiplexes REAPI clients
//! per `account/project` instance, which each connection declares (or which
//! the proxy recalls from the persisted registry for an Xcode ⌘B build).
//!
//! Environment:
//! - TUIST_CAS_PROXY_SOCKET: unix socket path to listen on
//!   (default ~/.local/state/tuist/cas-proxy.sock; see `default_proxy_socket`).
//!   With no home directory and no override the proxy refuses to start.
//! - TUIST_CAS_REMOTE_GRPC_URL: REAPI endpoint. Empty or unset while the
//!   account has none serving yet: the proxy then serves from the local cache
//!   and adopts the endpoint once resolution finds one.
//! - TUIST_CAS_TOKEN: initial bearer (set directly on CI). Absent on a dev
//!   machine: the proxy fetches one via the CLI (see TUIST_CAS_TUIST_BIN).
//! - TUIST_CAS_TUIST_BIN, TUIST_CAS_SERVER_URL: how to fetch/refresh the bearer
//!   by shelling out to the CLI; the CLI owns keychain + refresh.
//! - TUIST_CAS_PROXY_REGISTRY: path to persist the cas_path->instance map
//!   (default: alongside the socket)
//! - TUIST_CAS_JOBS_FILE: the CI jobs to stop after (see job_end.rs)
//! - TUIST_CAS_UPSTREAM_PLUGIN: path to libToolchainCASPlugin.dylib
//! - TUIST_CAS_LOG: append stats/diagnostics
//! - TUIST_CAS_CLASSICAL_KEY_EXCHANGE: `1` offers Kura only classical TLS
//!   key exchange (see `certificate_trust::CLASSICAL_KEY_EXCHANGE_ENV`)

use std::os::unix::net::UnixListener;

use tuist_cas_plugin::proxy::Proxy;
use tuist_cas_plugin::proxy_proto::ProxyClient;
use tuist_cas_plugin::token::TokenProvider;

// Refresh the bearer only inside this window before its JWT expiry, checked
// every maintenance tick. Kept under the CLI's own 30s refresh threshold so a
// proactive fetch mints a fresh token instead of returning the still-valid one,
// and above the 10s tick interval so a tick cannot step over the window (see
// token::TokenProvider::refresh_if_expiring).
const TOKEN_REFRESH_LEAD: std::time::Duration = std::time::Duration::from_secs(25);

/// The Tuist release this binary ships in, stamped by `cli:bundle`. Builds
/// outside a release report the crate version.
const VERSION: &str = match option_env!("TUIST_CAS_RELEASE_VERSION") {
    Some(version) => version,
    None => env!("CARGO_PKG_VERSION"),
};

const USAGE: &str = "\
usage: tuist-cas-proxy
       tuist-cas-proxy --drain <cas-path> [--socket <path>] [--timeout-ms <n>]
       tuist-cas-proxy --prune <cas-path> [--socket <path>] [--limit-bytes <n>]
       tuist-cas-proxy --version
       tuist-cas-proxy --help

Without arguments, serves the machine's compilation cache on
TUIST_CAS_PROXY_SOCKET. `tuist setup cache` runs it for you.

<cas-path> is one store, such as <COMPILATION_CACHE_CAS_PATH>/plugin; each
lane (plugin, builtin) is its own store, drained and pruned separately.
--drain exits 0 drained, 3 publications remain. --prune exits 0 pruned,
4 held open by another process (close Xcode and retry). Both exit 64 for a
path that is not a store.
";

/// `--drain <cas-path> [--timeout-ms <n>]`: ask the RUNNING proxy whether every
/// publication it holds for that CAS path has reached the remote, and wait for
/// it. The caller is a runner VM's teardown, deciding whether the cache image
/// this store is folded into may be promoted as the account's master.
///
/// Exit codes are the three answers a caller must keep apart:
///   0 - drained; nothing this store recorded is missing from the remote.
///   3 - records remain; promoting this store hands other hosts associations
///       whose objects nothing can produce.
///   * - could not ask (no proxy listening, one too old to know the op, or this
///       binary never ran at all). Not an answer: the caller falls back to
///       watching the spool itself.
///
/// "Records remain" is deliberately NOT exit 1. That is what every wrapper,
/// shim and startup failure between the caller and this binary returns, and a
/// caller that read one of those as an authoritative answer would act on a
/// verdict nothing produced.
fn drain(arguments: &[String]) -> i32 {
    let value_of = |name: &str| {
        arguments
            .iter()
            .position(|argument| argument == name)
            .and_then(|at| arguments.get(at + 1))
            .cloned()
    };
    let Some(cas_path) = value_of("--drain") else {
        eprintln!("--drain requires a CAS path");
        return 1;
    };
    if let Err(reason) = tuist_cas_plugin::proxy::check_store_path(&cas_path) {
        eprintln!("{reason}");
        return NOT_A_STORE;
    }
    let timeout = value_of("--timeout-ms")
        .and_then(|millis| millis.parse::<u64>().ok())
        .map_or(DEFAULT_DRAIN_TIMEOUT, std::time::Duration::from_millis);
    let Some(socket_path) = value_of("--socket").or_else(tuist_cas_plugin::proxy_socket) else {
        eprintln!("cas drain could not run ({NO_SOCKET})");
        return 1;
    };
    // No instance: the proxy resolves the path's own from its registry, which
    // the build that wrote the spool primed.
    match (ProxyClient { socket_path }).drain(&cas_path, "", timeout) {
        Ok(0) => {
            eprintln!("cas publications drained for {cas_path}");
            0
        }
        Ok(owed) => {
            eprintln!("{owed} cas publication(s) never reached the remote for {cas_path}");
            3
        }
        Err(reason) => {
            eprintln!("cas drain could not run ({reason})");
            1
        }
    }
}

const DEFAULT_DRAIN_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(120);

const NO_SOCKET: &str =
    "no home directory to find the proxy socket in; set HOME or TUIST_CAS_PROXY_SOCKET";

/// The path holds no store (EX_USAGE, like any other argument we cannot use).
const NOT_A_STORE: i32 = 64;
/// A prune that could not rotate a store something else holds open.
const HELD_OPEN: i32 = 4;

/// `--prune <cas-path> [--limit-bytes <n>]`: bound that store on disk -- rotate
/// its generation chain against the limit and delete the generations that fall
/// off it. The caller is a runner VM's teardown, run after the build's handles
/// are closed and before the cache image is measured and promoted, because
/// nothing else ever collects those generations: `COMPILATION_CACHE_LIMIT_SIZE`
/// alone bounds a generation, not the directory, so an uncollected store grows
/// without bound (measured to 9.4x its limit, still climbing).
///
/// It asks the RUNNING proxy first and only prunes in-process if the proxy says
/// it holds no handle on the path. That order is load-bearing rather than an
/// optimisation: only the proxy can rotate a store it holds open.
///
/// Exit 0 pruned (or found nothing to collect), 1 could not, 4 pruned only what
/// was already off the chain because something other than the proxy holds the
/// store open (close Xcode and run it again). Both `--drain` and `--prune` exit
/// `NOT_A_STORE` for a path holding no store, naming any stores beneath it:
/// the COMPILATION_CACHE_CAS_PATH directory holds one per lane.
fn prune(arguments: &[String]) -> i32 {
    let value_of = |name: &str| {
        arguments
            .iter()
            .position(|argument| argument == name)
            .and_then(|at| arguments.get(at + 1))
            .cloned()
    };
    let Some(cas_path) = value_of("--prune") else {
        eprintln!("--prune requires a CAS path");
        return 1;
    };
    if let Err(reason) = tuist_cas_plugin::proxy::check_store_path(&cas_path) {
        eprintln!("{reason}");
        return NOT_A_STORE;
    }
    // 0 = impose no budget: prune against whatever limit the store carries.
    let limit_bytes = value_of("--limit-bytes")
        .and_then(|bytes| bytes.parse::<u64>().ok())
        .unwrap_or(0);
    let socket_path = value_of("--socket").or_else(tuist_cas_plugin::proxy_socket);

    let asked = match socket_path {
        Some(socket_path) => (ProxyClient { socket_path }).prune(&cas_path, limit_bytes),
        None => Err(NO_SOCKET.to_string()),
    };
    let why_local = match asked {
        Ok(Some(reclaimed)) => {
            eprintln!("proxy pruned {cas_path}, reclaiming {reclaimed} bytes");
            return 0;
        }
        Ok(None) => "the proxy holds no handle on it",
        // Not an answer about whether a handle is held. Try anyway -- the common
        // case is no proxy at all -- but say why the result may be a no-op.
        Err(reason) => {
            eprintln!("cas prune could not ask the proxy ({reason})");
            "the proxy could not be asked"
        }
    };
    match tuist_cas_plugin::proxy::prune_store(&cas_path, limit_bytes) {
        Ok(pruned) => {
            let held = if pruned.held_open { ", held open elsewhere so not rotated" } else { "" };
            eprintln!(
                "pruned {cas_path} directly ({why_local}{held}), reclaiming {} bytes",
                pruned.reclaimed
            );
            if pruned.held_open { HELD_OPEN } else { 0 }
        }
        Err(reason) => {
            eprintln!("cas prune failed for {cas_path} ({why_local}): {reason}");
            1
        }
    }
}

fn main() {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    if arguments.iter().any(|argument| argument == "--drain") {
        std::process::exit(drain(&arguments));
    }
    if arguments.iter().any(|argument| argument == "--prune") {
        std::process::exit(prune(&arguments));
    }
    // Serving takes over the machine's socket, so only a bare invocation may
    // reach it.
    match arguments.as_slice() {
        [] => {}
        [command] if matches!(command.as_str(), "version" | "--version" | "-V") => {
            println!("{VERSION}");
            return;
        }
        [command] if matches!(command.as_str(), "help" | "--help" | "-h") => {
            print!("{USAGE}");
            return;
        }
        _ => {
            eprintln!("tuist-cas-proxy: unrecognized arguments: {}", arguments.join(" "));
            eprint!("{USAGE}");
            std::process::exit(64);
        }
    }

    let Some(socket_path) = tuist_cas_plugin::proxy_socket() else {
        eprintln!("tuist-cas-proxy cannot start: {NO_SOCKET}");
        std::process::exit(2);
    };
    let grpc_url = std::env::var("TUIST_CAS_REMOTE_GRPC_URL").unwrap_or_default();
    let tokens = TokenProvider::from_env();
    // Resolve the upstream via the shared `upstream_path()` so the proxy gets the
    // same `xcode-select` fallback as the plugin. `tuist setup cache` hands the
    // launchd proxy the Xcode it resolved as DEVELOPER_DIR, but a proxy started
    // any other way may have none, so without this it would fall back to the
    // hardcoded `/Applications/Xcode.app` and fail to load Apple's plugin on any
    // versioned Xcode install (every resolve then misses).
    let upstream_plugin = tuist_cas_plugin::upstream_path();
    let registry_path = std::env::var("TUIST_CAS_PROXY_REGISTRY")
        .unwrap_or_else(|_| format!("{socket_path}.registry"));

    use std::os::unix::fs::PermissionsExt;
    if let Some(parent) = std::path::Path::new(&socket_path).parent() {
        let _ = std::fs::create_dir_all(parent);
        // Owner-only: the socket carries this user's cache token, so no other
        // user on the machine may reach it.
        let _ = std::fs::set_permissions(parent, std::fs::Permissions::from_mode(0o700));
    }
    // A proxy still listening keeps serving builds; unlinking its socket would
    // leave it running unreachable. A socket left by a proxy that exited
    // refuses the connection and is replaced.
    if std::os::unix::net::UnixStream::connect(&socket_path).is_ok() {
        eprintln!("another tuist-cas-proxy is already listening on {socket_path}");
        std::process::exit(2);
    }
    let _ = std::fs::remove_file(&socket_path);
    let listener = match UnixListener::bind(&socket_path) {
        Ok(listener) => listener,
        Err(error) => {
            eprintln!("bind {socket_path}: {error}");
            std::process::exit(2);
        }
    };
    let _ = std::fs::set_permissions(&socket_path, std::fs::Permissions::from_mode(0o600));

    // Per-node transfer analytics into cas_analytics.db, for parity with the
    // Swift `CASAnalyticsDatabase`; the CLI ships this db with the build report.
    let analytics = std::env::var("TUIST_CAS_ANALYTICS_DB")
        .ok()
        .filter(|path| !path.is_empty())
        .and_then(|path| tuist_cas_plugin::analytics::Analytics::open(&path));

    let proxy = Proxy::new(
        grpc_url,
        tokens,
        upstream_plugin,
        Some(std::path::PathBuf::from(registry_path)),
        analytics,
    );

    if ["TUIST_CAS_PLUGIN_PATH", "TUIST_CAS_PROXY_PATH"].iter()
        .all(|key| std::env::var(key).unwrap_or_default().is_empty())
    {
        if let (Ok(target), Ok(executable), Ok(version)) = (
            std::env::var("TUIST_CAS_PROXY_LAUNCH_TARGET"),
            std::env::var("TUIST_CAS_TUIST_BIN"),
            std::env::var("TUIST_CAS_TUIST_VERSION"),
        ) {
            let plugin = std::env::var_os("TUIST_CAS_BUNDLED_PLUGIN").map(std::path::PathBuf::from);
            if let Err(error) = tuist_cas_plugin::proxy_upgrade::refresh_plugin(
                std::path::Path::new(&target), std::path::Path::new(&executable), &version, plugin.as_deref(),
            ) {
                tuist_cas_plugin::log_line(&format!("could not refresh the installed cache plugin: {error}"));
            }
        }
    }

    // Before the prefetch, which opens and warms the store of every registered
    // path.
    proxy.forget_unused_paths();

    // Snapshots for every instance the persisted registry knows start
    // fetching now, so the first build after a proxy restart begins with the
    // snapshot (and its bulk warm) already in flight. The stores are bounded
    // first, because the warm opens them and an open store cannot rotate, and
    // off the main thread, because collecting a generation can take a while.
    std::thread::spawn(move || {
        proxy.bound_registered_stores();
        proxy.prefetch_known_snapshots();
    });

    // Periodic sweep of orphaned publication records + token refresh + stats.
    std::thread::spawn(move || loop {
        std::thread::sleep(std::time::Duration::from_secs(10));
        proxy.sweep();
        proxy.enforce_cache_bounds();
        proxy.reclaim_idle();
        proxy.forget_unused_paths();
        proxy.bound_stores();
        proxy.maintain_token(TOKEN_REFRESH_LEAD);
        proxy.refresh_snapshots();
        proxy.refresh_view_keys();
        let stats = proxy.stats_line();
        if !stats.is_empty() {
            tuist_cas_plugin::log_line(&format!("proxy stats: {stats}"));
        }
        if let (Ok(path), Ok(version)) = (
            std::env::var("TUIST_CAS_PROXY_LAUNCH_TARGET"),
            std::env::var("TUIST_CAS_TUIST_VERSION"),
        ) {
            if tuist_cas_plugin::proxy_upgrade::launch_target_changed(std::path::Path::new(&path), &version) {
                proxy.allow_idle_upgrade();
            }
        }
    });

    // Store work that has not returned is reported from a thread of its own:
    // the maintenance loop above does store work itself, and could be the
    // thing that is stuck.
    std::thread::spawn(move || loop {
        std::thread::sleep(tuist_cas_plugin::proxy::STORE_STALL_CHECK_INTERVAL);
        proxy.report_stalled_store_work();
    });

    // Endpoint resolution on a tick of its own, shorter than the sweep's: a
    // cache being prepared is asked about every second. `refresh_endpoint`
    // resolves only once its interval has passed.
    std::thread::spawn(move || loop {
        std::thread::sleep(tuist_cas_plugin::proxy::ENDPOINT_RESOLUTION_TICK);
        proxy.refresh_endpoint();
    });

    // Not before the socket is bound: a proxy that lost it to another one must
    // not remove that one's agent.
    if let Some(jobs_file) = std::env::var_os(tuist_cas_plugin::job_end::JOBS_FILE_ENV) {
        std::thread::spawn(move || {
            tuist_cas_plugin::job_end::stop_when_jobs_end(proxy, std::path::Path::new(&jobs_file));
            std::process::exit(0);
        });
    }

    let policy = format!(
        "proxy certificate_policy={} key_exchange={} pid={}",
        tuist_cas_plugin::certificate_trust::POLICY_ID,
        if tuist_cas_plugin::certificate_trust::classical_key_exchange() {
            "classical"
        } else {
            "hybrid"
        },
        std::process::id()
    );
    eprintln!("{policy}");
    tuist_cas_plugin::log_line(&policy);
    eprintln!("tuist-cas-proxy listening on {socket_path}");
    proxy.serve(listener);
    // KeepAlive.SuccessfulExit=false restarts only an unsuccessful exit. No
    // requests remain, and the new owner replays any durable publication spool.
    tuist_cas_plugin::log_line("proxy idle; restarting through the updated launcher");
    std::process::exit(75);
}
