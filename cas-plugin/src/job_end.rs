//! Stops the proxy once the CI jobs that set it up have ended.
//!
//! On a self-hosted GitHub Actions runner `tuist setup cache` hands the launch
//! agent the job's `TUIST_TOKEN`, and the agent outlives the job, so a later job
//! of the same user could read it from the plist, `launchctl print` or `ps`. For
//! such a job setup sets `TUIST_CAS_JOBS_FILE`, naming a file that lists the
//! runner process of every job using the proxy. Once none of them runs, this
//! removes the plist, finishes pending uploads within `UPLOAD_BUDGET`, and boots
//! the agent out of launchd, which holds its environment until then.
//!
//! Setup holds `cas-setup.lock` from recording its job until its agent is ready,
//! so taking the same lock before acting is what keeps a job that starts while
//! the previous one ends from losing the proxy it was just given.

use std::path::{Path, PathBuf};
use std::time::Duration;

use crate::proxy::Proxy;

pub const JOBS_FILE_ENV: &str = "TUIST_CAS_JOBS_FILE";

const POLL_INTERVAL: Duration = Duration::from_secs(2);
/// How long uploads may keep the agent, and so the token, after the last job.
const UPLOAD_BUDGET: Duration = Duration::from_secs(120);

/// Written by `CacheProxyJobStore` in the CLI.
#[derive(Clone, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct Jobs {
    launch_agent: PathBuf,
    jobs: Vec<Job>,
}

/// A process and when it started, since macOS reuses process identifiers.
#[derive(Clone, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct Job {
    process_identifier: i32,
    /// Microseconds since the Unix epoch.
    started_at: u64,
}

impl Jobs {
    fn read(path: &Path) -> Option<Self> {
        serde_json::from_slice(&std::fs::read(path).ok()?).ok()
    }

    fn any_running(&self) -> bool {
        self.jobs
            .iter()
            .any(|job| process_started_at(job.process_identifier) == Some(job.started_at))
    }
}

/// Returns only when the agent could not be removed from launchd, after which
/// the caller should exit successfully so launchd does not restart it.
pub fn stop_when_jobs_end(proxy: &'static Proxy, jobs_file: &Path) {
    let lock_file = jobs_file.with_file_name("cas-setup.lock");
    // A file that cannot be read says nothing about the jobs, so the last list
    // read stands.
    let mut known: Option<Jobs> = None;
    loop {
        std::thread::sleep(POLL_INTERVAL);
        known = Jobs::read(jobs_file).or(known);
        if known.as_ref().is_none_or(Jobs::any_running) {
            continue;
        }

        let Ok(lock) = hold_setup_lock(&lock_file) else { continue };
        known = Jobs::read(jobs_file).or(known);
        let Some(jobs) = known.as_ref().filter(|jobs| !jobs.any_running()) else {
            continue;
        };
        // First, so the token leaves the disk before the uploads finish, and so
        // a setup from here on installs its own agent instead of keeping this one.
        if let Err(error) = remove(&jobs.launch_agent) {
            crate::log_line(&format!("proxy could not remove its launch agent: {error}"));
            continue;
        }
        drop(lock);

        crate::log_line("proxy stopping: the CI jobs that set it up have ended");
        match proxy.finish_uploads(UPLOAD_BUDGET) {
            Some(0) => {}
            Some(owed) => crate::log_line(&format!(
                "proxy stopping with {owed} upload(s) unfinished; they stay on disk for the next proxy"
            )),
            None => crate::log_line("proxy stopping: uploads did not finish in time"),
        }

        let Ok(_lock) = hold_setup_lock(&lock_file) else { continue };
        // A setup that ran meanwhile booted this process out and owns the label.
        if jobs.launch_agent.exists() {
            continue;
        }
        let _ = std::fs::remove_file(jobs_file);
        boot_out(&jobs.launch_agent);
        return;
    }
}

/// `launchctl bootout` ends this process, so it only returns when it failed.
fn boot_out(launch_agent: &Path) {
    let Some(label) = launch_agent.file_stem().and_then(|stem| stem.to_str()) else {
        return;
    };
    let uid = unsafe { libc::getuid() };
    let mut results = Vec::new();
    for domain in ["gui", "user"] {
        let target = format!("{domain}/{uid}/{label}");
        results.push(
            match std::process::Command::new("/bin/launchctl").args(["bootout", &target]).output() {
                Ok(output) => format!(
                    "{target}: {} {}",
                    output.status,
                    String::from_utf8_lossy(&output.stderr).trim()
                ),
                Err(error) => format!("{target}: {error}"),
            },
        );
    }
    std::thread::sleep(Duration::from_secs(5));
    crate::log_line(&format!(
        "proxy could not boot its launch agent out, so launchd keeps its environment; exiting ({})",
        results.join("; ")
    ));
}

fn remove(path: &Path) -> std::io::Result<()> {
    match std::fs::remove_file(path) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(error),
        _ => Ok(()),
    }
}

/// Takes the lock `tuist setup cache` holds while it installs the agent.
/// Released when the returned file closes. `None` when the state directory is
/// gone, which leaves no setup to wait for.
fn hold_setup_lock(path: &Path) -> std::io::Result<Option<std::fs::File>> {
    use std::os::fd::AsRawFd;
    let file = match std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(path)
    {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        file => file?,
    };
    while unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX) } != 0 {
        let error = std::io::Error::last_os_error();
        if error.kind() != std::io::ErrorKind::Interrupted {
            return Err(error);
        }
    }
    Ok(Some(file))
}

/// `None` once the process has exited, reaped or not.
#[cfg(target_os = "macos")]
fn process_started_at(pid: i32) -> Option<u64> {
    let mut info: libc::proc_bsdinfo = unsafe { std::mem::zeroed() };
    let size = std::mem::size_of::<libc::proc_bsdinfo>() as i32;
    let read = unsafe {
        libc::proc_pidinfo(pid, libc::PROC_PIDTBSDINFO, 0, (&raw mut info).cast(), size)
    };
    (read == size).then(|| info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
}

/// launchd, and so the agent this ends, exists only on macOS.
#[cfg(not(target_os = "macos"))]
fn process_started_at(_pid: i32) -> Option<u64> {
    None
}
