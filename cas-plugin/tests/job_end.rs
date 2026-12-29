//! The proxy of a self-hosted CI job serves while the job runs and, once it has
//! ended, removes its launch agent and exits successfully, which is what keeps
//! launchd from starting it again.
#![cfg(target_os = "macos")]

use std::os::unix::net::UnixStream;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

fn started_at(pid: u32) -> u64 {
    let mut info: libc::proc_bsdinfo = unsafe { std::mem::zeroed() };
    let size = std::mem::size_of::<libc::proc_bsdinfo>() as i32;
    let read = unsafe {
        libc::proc_pidinfo(pid as i32, libc::PROC_PIDTBSDINFO, 0, (&raw mut info).cast(), size)
    };
    assert_eq!(read, size);
    info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
}

fn job() -> Child {
    Command::new("/bin/sleep").arg("120").spawn().expect("job")
}

fn end(mut job: Child) {
    job.kill().expect("kill");
    job.wait().expect("reap");
}

fn write_jobs(path: &Path, launch_agent: &Path, jobs: &[(u32, u64)]) {
    let jobs: Vec<_> = jobs
        .iter()
        .map(|(pid, at)| serde_json::json!({"processIdentifier": pid, "startedAt": at}))
        .collect();
    let contents = serde_json::json!({"launchAgent": launch_agent, "jobs": jobs}).to_string();
    std::fs::write(path, contents).expect("jobs");
}

fn start_proxy(dir: &Path, jobs_file: &Path, socket: &Path) -> Child {
    Command::new(env!("CARGO_BIN_EXE_tuist-cas-proxy"))
        .env_clear()
        .env("HOME", dir)
        .env("TUIST_CAS_PROXY_SOCKET", socket)
        .env("TUIST_CAS_TOKEN", "test")
        .env("TUIST_CAS_JOBS_FILE", jobs_file)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("proxy")
}

/// `tuist setup cache` holds the lock while it records its job, so a proxy whose
/// last job ended meanwhile has to wait for it and then look at the list again.
#[test]
fn a_job_being_set_up_when_the_last_one_ends_keeps_the_proxy() {
    use std::os::fd::AsRawFd;
    let dir = std::path::PathBuf::from(format!("/tmp/tuist-job-lock-{}", std::process::id()));
    std::fs::create_dir_all(&dir).expect("dir");
    let jobs_file = dir.join("cas-jobs.json");
    let plist = dir.join(format!("tuist.test.job-lock-{}.plist", std::process::id()));
    std::fs::write(&plist, "token").expect("plist");
    let (first, second) = (job(), job());
    write_jobs(&jobs_file, &plist, &[(first.id(), started_at(first.id()))]);
    let mut proxy = start_proxy(&dir, &jobs_file, &dir.join("proxy.sock"));

    let setup = std::fs::File::create(dir.join("cas-setup.lock")).expect("lock");
    assert_eq!(unsafe { libc::flock(setup.as_raw_fd(), libc::LOCK_EX) }, 0);
    end(first);
    std::thread::sleep(Duration::from_secs(5));
    let kept_while_locked = plist.exists();
    write_jobs(&jobs_file, &plist, &[(second.id(), started_at(second.id()))]);
    drop(setup);
    std::thread::sleep(Duration::from_secs(5));
    let running = proxy.try_wait().expect("poll").is_none();
    let kept = plist.exists();

    end(second);
    proxy.kill().ok();
    proxy.wait().ok();
    std::fs::remove_dir_all(&dir).ok();
    assert!(kept_while_locked, "removed the agent while a setup held the lock");
    assert!(running && kept, "stopped under the job that had just been set up");
}

#[test]
fn the_proxy_outlives_neither_its_last_job_nor_a_reused_process_identifier() {
    // Short: a Unix socket path holds about 100 bytes.
    let dir = std::path::PathBuf::from(format!("/tmp/tuist-job-end-{}", std::process::id()));
    std::fs::create_dir_all(&dir).expect("dir");
    let jobs_file = dir.join("cas-jobs.json");
    // A label launchd does not know, so booting it out touches nothing.
    let plist = dir.join(format!("tuist.test.job-end-{}.plist", std::process::id()));
    let socket = dir.join("proxy.sock");
    std::fs::write(&plist, "token").expect("plist");

    let (first, second) = (job(), job());
    // This test's own process with another start time: an identifier reused since.
    let reused = (std::process::id(), 1);
    write_jobs(&jobs_file, &plist, &[(first.id(), started_at(first.id())), reused]);
    let mut proxy = start_proxy(&dir, &jobs_file, &socket);

    // A second job joins before the first ends, and the proxy is still its.
    std::thread::sleep(Duration::from_secs(3));
    let both = [(first.id(), started_at(first.id())), (second.id(), started_at(second.id())), reused];
    write_jobs(&jobs_file, &plist, &both);
    end(first);
    std::thread::sleep(Duration::from_secs(5));
    assert!(proxy.try_wait().expect("poll").is_none());
    assert!(plist.exists());
    UnixStream::connect(&socket).expect("still serving the second job");

    end(second);
    let started = Instant::now();
    let status = loop {
        if let Some(status) = proxy.try_wait().expect("poll") {
            break status;
        }
        if started.elapsed() > Duration::from_secs(30) {
            proxy.kill().ok();
            panic!("the proxy outlived its jobs");
        }
        std::thread::sleep(Duration::from_millis(100));
    };
    assert!(status.success(), "{status:?}");
    assert!(!plist.exists());
    std::fs::remove_dir_all(&dir).ok();
}
