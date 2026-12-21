#!/usr/bin/env python3
"""Shared simulator VMs: per-tenant CPU and memory budgets, and admission.

macOS has no cgroups or per-user memory caps, so one tenant's simulators can
starve every other tenant on the VM, or restart the guest (four rendering
simulators did once on 8 vCPU). This root LaunchDaemon samples CPU and memory
footprint per tenant UID and acts on the tenant over its budget:

  CPU over budget while the VM is contended  -> background priority
  memory over budget                          -> background priority
  memory over budget for mem_grace_s, or
    at once under memory pressure "warn"      -> shut down its simulators
  CPU over budget and contended for
    cpu_grace_s                               -> shut down its simulators
  still over kill_after_s later               -> SIGKILL all its processes
  memory pressure "critical"                  -> shut down the simulators of
                                                 the tenant using the most memory

CPU over budget is tolerated while the VM has idle cores: idle CPU harms nobody,
and a simulator's own boot or clone saturates the VM for 60 to 90 s.

Subcommands:
  serve                 run the daemon (LaunchDaemon dev.tuist.tenant-watchdog)
  admit -- cmd...       run cmd only if the VM has room for one more rendering
                        simulator, one admitted command at a time; exits 75
                        (EX_TEMPFAIL) when refused

Settings come from defaults, overridden by /var/db/tuist-tenants/watchdog.json,
which the daemon rereads when it changes.
"""

import argparse
import fcntl
import json
import os
import pwd
import re
import signal
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
CONFIG_PATH = "/var/db/tuist-tenants/watchdog.json"
RUN_DIR = "/var/run/tuist-tenant-watchdog"
STATE_PATH = os.path.join(RUN_DIR, "state.json")
LOCK_PATH = os.path.join(RUN_DIR, "admit.lock")
EX_TEMPFAIL = 75
GIB = 1 << 30

DEFAULTS = {
    "tenant_uid_min": 600,
    "tenant_uid_max": 59999,
    "interval_s": 2,
    # A rendering simulator takes about 2 cores; an idle one about 2.6 GiB
    # compressed (density measurements, 8 vCPU / 24 GiB).
    "cpu_cores": 2.0,
    "mem_gib": 6.0,
    # The VM counts as contended when fewer cores than this are idle.
    "contended_idle_cores": 1.0,
    "cpu_grace_s": 300,
    "mem_grace_s": 30,
    "kill_after_s": 15,
    "recover_s": 10,
    "admit_min_free_gib": 4.0,
    "admit_min_idle_cores": 2.0,
    "admit_lock_wait_s": 300,
}

# kern.memorystatus_vm_pressure_level
PRESSURE_NORMAL, PRESSURE_WARN, PRESSURE_CRITICAL = 1, 2, 4

# <sys/resource.h>
PRIO_DARWIN_PROCESS = 4
PRIO_DARWIN_BG = 0x1000


def load_config(path=CONFIG_PATH):
    cfg = dict(DEFAULTS)
    try:
        with open(path) as f:
            override = json.load(f)
    except FileNotFoundError:
        return cfg
    for key, value in override.items():
        if key not in DEFAULTS:
            raise ValueError(f"unknown watchdog setting: {key}")
        cfg[key] = type(DEFAULTS[key])(value)
    return cfg


class TenantState:
    def __init__(self):
        self.throttled = False
        self.cpu_over_since = None
        self.mem_over_since = None
        self.under_since = None
        self.stage = "ok"  # ok | devices_shut | killed
        self.stage_since = None


def decide(now, samples, system, cfg, states):
    """Returns [(action, uid, reason)] and updates states in place.

    samples: {uid: (cpu_percent, footprint_bytes)} for tenants with processes.
    system: {"idle_cores": float, "pressure": int}.
    Actions: throttle, unthrottle, shutdown_devices, kill.
    """
    actions = []
    for uid in list(states):
        if uid not in samples:
            del states[uid]
    contended = system["idle_cores"] < cfg["contended_idle_cores"]
    pressure = system["pressure"]
    escalated = False
    for uid in sorted(samples):
        cpu, mem = samples[uid]
        st = states.setdefault(uid, TenantState())
        cpu_over = cpu / 100.0 > cfg["cpu_cores"] and contended
        mem_over = mem > cfg["mem_gib"] * GIB
        st.cpu_over_since = (now if st.cpu_over_since is None else st.cpu_over_since) if cpu_over else None
        st.mem_over_since = (now if st.mem_over_since is None else st.mem_over_since) if mem_over else None
        over = cpu_over or mem_over

        if not over:
            st.under_since = now if st.under_since is None else st.under_since
            if (st.throttled or st.stage != "ok") and now - st.under_since >= cfg["recover_s"]:
                if st.throttled:
                    actions.append(("unthrottle", uid, "back under budget"))
                st.throttled = False
                st.stage = "ok"
                st.stage_since = None
            continue
        st.under_since = None

        why = (f"cpu {cpu:.0f}% > {cfg['cpu_cores'] * 100:.0f}% while contended" if cpu_over
               else f"memory {mem / GIB:.2f} GiB > {cfg['mem_gib']} GiB")
        if not st.throttled:
            st.throttled = True
            actions.append(("throttle", uid, why))

        if st.stage == "ok":
            mem_due = mem_over and (now - st.mem_over_since >= cfg["mem_grace_s"] or pressure >= PRESSURE_WARN)
            cpu_due = cpu_over and now - st.cpu_over_since >= cfg["cpu_grace_s"]
            if mem_due or cpu_due:
                st.stage, st.stage_since = "devices_shut", now
                actions.append(("shutdown_devices", uid, why))
                escalated = True
        elif now - st.stage_since >= cfg["kill_after_s"]:
            st.stage, st.stage_since = "killed", now
            actions.append(("kill", uid, why))
            escalated = True

    if pressure >= PRESSURE_CRITICAL and not escalated:
        candidates = [uid for uid in samples if states[uid].stage == "ok"]
        if candidates:
            uid = max(candidates, key=lambda u: samples[u][1])
            st = states[uid]
            st.stage, st.stage_since = "devices_shut", now
            actions.append(("shutdown_devices", uid, "critical memory pressure, largest tenant"))
    return actions


def capacity_refusal(free_bytes, idle_cores, pressure, cfg):
    """None when the VM has room for one more rendering simulator, else why not."""
    if pressure >= PRESSURE_WARN:
        return f"memory pressure level {pressure}"
    if free_bytes < cfg["admit_min_free_gib"] * GIB:
        return f"{free_bytes / GIB:.1f} GiB free < {cfg['admit_min_free_gib']} GiB"
    if idle_cores < cfg["admit_min_idle_cores"]:
        return f"{idle_cores:.1f} idle cores < {cfg['admit_min_idle_cores']}"
    return None


_SIZE = re.compile(r"^([0-9.]+)([BKMGT]?)[+-]?$")
_UNITS = {"": 1, "B": 1, "K": 1 << 10, "M": 1 << 20, "G": 1 << 30, "T": 1 << 40}


def parse_size(text):
    m = _SIZE.match(text)
    if not m:
        raise ValueError(f"unexpected size: {text!r}")
    return int(float(m.group(1)) * _UNITS[m.group(2)])


def parse_top(output, ncpu, uid_min, uid_max):
    """Parses the last sample of `top -l N -stats pid,uid,cpu,mem`.

    Returns ({uid: (cpu_percent, footprint_bytes)} for tenant UIDs, idle_cores).
    top's first sample has no CPU deltas, so only the last one counts.
    """
    samples = output.split("Processes:")
    last = samples[-1]
    idle = re.search(r"CPU usage:.*?([0-9.]+)% idle", last)
    if not idle:
        raise ValueError("top output has no CPU usage line")
    idle_cores = float(idle.group(1)) / 100.0 * ncpu
    per_uid = {}
    in_table = False
    for line in last.splitlines():
        fields = line.split()
        if fields[:2] == ["PID", "UID"]:
            in_table = True
            continue
        if not in_table or len(fields) < 4 or not fields[0].isdigit():
            continue
        uid = int(fields[1])
        if not uid_min <= uid <= uid_max:
            continue
        cpu, mem = per_uid.get(uid, (0.0, 0))
        per_uid[uid] = (cpu + float(fields[2]), mem + parse_size(fields[3]))
    return per_uid, idle_cores


def sample(cfg, seconds):
    """Measures for `seconds`; returns (samples, idle_cores, pressure)."""
    out = subprocess.run(
        ["/usr/bin/top", "-l", "2", "-s", str(max(1, int(seconds))), "-stats", "pid,uid,cpu,mem"],
        capture_output=True, text=True, check=True,
    ).stdout
    samples, idle_cores = parse_top(out, os.cpu_count(), cfg["tenant_uid_min"], cfg["tenant_uid_max"])
    return samples, idle_cores, pressure_level()


def pressure_level():
    out = subprocess.run(["/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level"],
                         capture_output=True, text=True, check=True).stdout
    return int(out.strip())


def free_bytes():
    out = subprocess.run(["/usr/bin/memory_pressure", "-Q"], capture_output=True, text=True, check=True).stdout
    pct = re.search(r"free percentage: ([0-9]+)%", out)
    total = int(subprocess.run(["/usr/sbin/sysctl", "-n", "hw.memsize"],
                               capture_output=True, text=True, check=True).stdout)
    return total * int(pct.group(1)) // 100


def pids_of(uid):
    out = subprocess.run(["/usr/bin/pgrep", "-U", str(uid)], capture_output=True, text=True).stdout
    return [int(p) for p in out.split()]


def set_background(uid, on):
    for pid in pids_of(uid):
        try:
            os.setpriority(PRIO_DARWIN_PROCESS, pid, PRIO_DARWIN_BG if on else 0)
        except (ProcessLookupError, PermissionError):
            pass


def shutdown_devices(uid):
    name = pwd.getpwuid(uid).pw_name
    # Through tenant-execd, as the tenant, so it reaches its own CoreSimulatorService.
    cmd = [sys.executable, os.path.join(HERE, "tenant-execd.py"), "exec", name, "--",
           "/usr/bin/xcrun", "simctl", "shutdown", "all"]

    def run():
        try:
            subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=120)
        except subprocess.TimeoutExpired:
            log("shutdown_devices_timeout", uid, "simctl shutdown all outlived 120 s")

    threading.Thread(target=run, daemon=True).start()


def kill_all(uid):
    for pid in pids_of(uid):
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass


def log(action, uid, reason, **extra):
    entry = {"time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "action": action, "uid": uid,
             "reason": reason, **extra}
    print(json.dumps(entry), file=sys.stderr, flush=True)


def write_state(states, samples, system):
    tenants = {}
    for uid, st in states.items():
        cpu, mem = samples.get(uid, (0.0, 0))
        tenants[str(uid)] = {"cpu_percent": cpu, "footprint_bytes": mem, "throttled": st.throttled,
                             "stage": st.stage}
    tmp = STATE_PATH + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump({"time": time.time(), **system, "tenants": tenants}, f)
    os.replace(tmp, STATE_PATH)


def ensure_run_dir():
    os.makedirs(RUN_DIR, mode=0o700, exist_ok=True)
    os.chmod(RUN_DIR, 0o700)


def serve(config_path):
    ensure_run_dir()
    states = {}
    cfg, mtime = load_config(config_path), None
    while True:
        try:
            m = os.stat(config_path).st_mtime
        except FileNotFoundError:
            m = None
        if m != mtime:
            try:
                cfg, mtime = load_config(config_path), m
                log("config", None, "loaded", settings=cfg)
            except (ValueError, json.JSONDecodeError) as exc:
                log("config", None, f"ignored invalid {config_path}: {exc}")
                mtime = m
        try:
            samples, idle_cores, pressure = sample(cfg, cfg["interval_s"])
        except (subprocess.CalledProcessError, ValueError) as exc:
            log("sample_failed", None, str(exc))
            time.sleep(cfg["interval_s"])
            continue
        system = {"idle_cores": idle_cores, "pressure": pressure}
        for action, uid, reason in decide(time.monotonic(), samples, system, cfg, states):
            cpu, mem = samples[uid]
            log(action, uid, reason, cpu_percent=cpu, footprint_bytes=mem, **system)
            if action == "shutdown_devices":
                shutdown_devices(uid)
            elif action == "kill":
                kill_all(uid)
            elif action == "unthrottle":
                set_background(uid, False)
        # Processes a throttled tenant started since the last tick get it too.
        for uid, st in states.items():
            if st.throttled:
                set_background(uid, True)
        write_state(states, samples, system)


def admit(cmd, cfg, measure, lock_path=LOCK_PATH, clock=time.monotonic, sleep=time.sleep):
    """Runs cmd under the admission lock if the VM has room; returns an exit code."""
    lock = open(lock_path, "a")
    deadline = clock() + cfg["admit_lock_wait_s"]
    while True:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            if clock() >= deadline:
                print(f"tenant-watchdog: refused: another admitted command held the lock for "
                      f"{cfg['admit_lock_wait_s']} s", file=sys.stderr)
                return EX_TEMPFAIL
            sleep(1)
    try:
        refusal = capacity_refusal(*measure(), cfg)
        if refusal:
            print(f"tenant-watchdog: refused: {refusal}", file=sys.stderr)
            return EX_TEMPFAIL
        return subprocess.run(cmd).returncode
    finally:
        lock.close()


def measure_capacity(cfg):
    _, idle_cores, pressure = sample(cfg, 1)
    return free_bytes(), idle_cores, pressure


def main(argv=None):
    parser = argparse.ArgumentParser(prog="tenant-watchdog.py")
    parser.add_argument("--config", default=CONFIG_PATH)
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("serve")
    p_admit = sub.add_parser("admit")
    p_admit.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args(argv)
    if os.geteuid() != 0:
        print("tenant-watchdog: run as root", file=sys.stderr)
        return 1
    if args.cmd == "serve":
        serve(args.config)
        return 0
    cmd = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not cmd:
        print("tenant-watchdog: admit needs a command", file=sys.stderr)
        return 2
    cfg = load_config(args.config)
    ensure_run_dir()
    return admit(cmd, cfg, lambda: measure_capacity(cfg))


if __name__ == "__main__":
    sys.exit(main())
