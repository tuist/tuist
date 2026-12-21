#!/usr/bin/env python3
"""Times the same verbs on the same screen through AXe, baguette (CLI and `baguette serve`),
agent-device (CLI to its daemon) and `simstream engine`, so the four can be compared.

Usage: tools/bench-rivals.py <udid> [runs]   (Settings must be installed; the run drives it)
Each tool is timed from the caller's side, as an agent would see it: process start for CLIs,
request to reply for resident ones. tap_label alternates General and its back button "Settings",
so it includes waiting for the push and pop transitions."""
import json, os, shutil, statistics, subprocess, sys, time, urllib.request

U = sys.argv[1]
N = int(sys.argv[2]) if len(sys.argv) > 2 else 15
HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.join(HERE, "..", ".build", "release", "simstream")
AXE = "/opt/axe/axe"
W, H = 402, 874  # iPhone 17/18 Pro points


def sh(*a, check=True):
    r = subprocess.run(a, capture_output=True, text=True, timeout=120)
    if check and r.returncode != 0:
        raise RuntimeError(f"{a[:3]}: {r.stderr[-300:]} {r.stdout[-300:]}")
    return r.stdout


def reset():
    sh("xcrun", "simctl", "terminate", U, "com.apple.Preferences", check=False)
    sh("xcrun", "simctl", "launch", U, "com.apple.Preferences")
    time.sleep(3)
    # Settings restores its last page; its back button is "Settings" one level down.
    sh(AXE, "tap", "--label", "Settings", "--wait-timeout", "1", "--udid", U, check=False)
    time.sleep(1.5)


def timed(f):
    t = time.perf_counter(); f(); return (time.perf_counter() - t) * 1000


def stats(v):
    v = sorted(v)
    return {"p50": round(v[len(v) // 2], 1), "p90": round(v[min(len(v) - 1, int(len(v) * 0.9))], 1), "min": round(v[0], 1)}


def run(tool, verbs):
    out = {}
    reset()
    for name, f in verbs.items():
        if f is None:
            continue
        try:
            f(0); f(1)  # warm-up, not counted; a label pair ends back where it started
            out[name] = stats([timed(lambda i=i: f(i)) for i in range(N)])
        except Exception as e:  # a verb a tool lacks or that failed
            out[name] = {"error": str(e)[:160]}
        print(f"{tool:<16} {name:<12} {out[name]}", flush=True)
    return out


def label_pair(tap):
    # Even runs open About, odd runs go back; an odd total leaves us on About, so the next
    # tool starts from a fresh launch anyway.
    return lambda i: tap("General" if i % 2 == 0 else "Settings")


results = {}

# AXe: one process per action, as the server's scripts run it today.
results["axe"] = run("axe", {
    "describe": lambda i: sh(AXE, "describe-ui", "--minimal-keys", "--udid", U),
    "tap_xy": lambda i: sh(AXE, "tap", "-x", "200", "-y", "60", "--udid", U),
    "tap_label": label_pair(lambda l: sh(AXE, "tap", "--label", l, "--wait-timeout", "5", "--udid", U)),
    "key": lambda i: sh(AXE, "key", "225", "--udid", U),
    "screenshot": lambda i: sh("xcrun", "simctl", "io", U, "screenshot", "/tmp/bench.png"),
})

# baguette CLI: one process per action.
results["baguette_cli"] = run("baguette cli", {
    "describe": lambda i: sh("baguette", "describe-ui", "--udid", U),
    "tap_xy": lambda i: sh("baguette", "tap", "--udid", U, "--x", "200", "--y", "60", "--width", str(W), "--height", str(H)),
    "tap_label": label_pair(lambda l: sh("baguette", "tap", "--udid", U, "--label", l)),
    "key": lambda i: sh("baguette", "key", "--udid", U, "--code", "Escape"),
    "screenshot": lambda i: sh("baguette", "screenshot", "--udid", U, "--format", "jpeg", "-o", "/tmp/bench.jpg"),
})

# baguette serve: resident, over HTTP on localhost.
serve = subprocess.Popen(["baguette", "serve", "--port", "8421", "--no-plugins"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    base = f"http://127.0.0.1:8421/devices/{U}"
    for _ in range(100):
        try: urllib.request.urlopen(f"{base}/describe-ui.json", timeout=5).read(); break
        except Exception: time.sleep(0.2)

    def post(body):
        req = urllib.request.Request(f"{base}/input", data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
        r = json.loads(urllib.request.urlopen(req, timeout=15).read())
        if r.get("ok") is False or r.get("error"):
            raise RuntimeError(r)

    results["baguette_serve"] = run("baguette serve", {
        "describe": lambda i: urllib.request.urlopen(f"{base}/describe-ui.json", timeout=15).read(),
        "tap_xy": lambda i: post({"type": "tap", "x": 200, "y": 60, "width": W, "height": H, "duration": 0.05}),
        "tap_label": None,  # needs x and y over HTTP; the CLI row covers it
        "key": lambda i: post({"type": "key", "code": "Escape"}),
        "screenshot": lambda i: urllib.request.urlopen(f"{base}/screenshot.jpg", timeout=15).read(),
    })
finally:
    serve.terminate(); serve.wait()

# agent-device: each CLI call goes to its resident daemon and XCTest runner.
if shutil.which("agent-device"):
    ad = lambda *a: sh("agent-device", *a, "--udid", U, "--json")
    try:
        reset()
        ad("open", "com.apple.Preferences", "--platform", "ios", "--timeout", "600000")
        results["agent_device"] = run("agent-device", {
            "describe": lambda i: ad("snapshot"),
            "tap_xy": lambda i: ad("press", "200", "60"),
            "tap_label": label_pair(lambda l: ad("press", l)),
            "key": None,  # no single-key command
            "screenshot": lambda i: ad("screenshot", "/tmp/bench-ad.png"),
        })
        results["agent_device"]["cli_floor"] = stats([timed(lambda: sh("agent-device", "--version")) for _ in range(5)])
    finally:
        subprocess.run(["agent-device", "close", "--udid", U], capture_output=True, timeout=120)

# simstream engine: one resident process, JSON lines over stdio.
p = subprocess.Popen([ENGINE, "engine", "--udid", U], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
assert json.loads(p.stdout.readline()).get("ready")
seq = [0]


def call(op):
    seq[0] += 1; op["id"] = seq[0]
    p.stdin.write(json.dumps(op) + "\n"); p.stdin.flush()
    r = json.loads(p.stdout.readline())
    if not r["ok"]:
        raise RuntimeError(r)


results["engine"] = run("engine", {
    "describe": lambda i: call({"op": "describe_ui", "fresh": True}),
    "describe_cached": lambda i: call({"op": "describe_ui"}),
    "tap_xy": lambda i: call({"op": "tap", "x": 200, "y": 60}),
    "tap_label": label_pair(lambda l: call({"op": "tap", "label": l, "deadlineMs": 5000})),
    "key": lambda i: call({"op": "key", "usage": 225}),
    "screenshot": lambda i: call({"op": "screenshot", "format": "jpeg", "path": "/tmp/bench-e.jpg"}),
    "screenshot_png": lambda i: call({"op": "screenshot", "path": "/tmp/bench-e.png"}),
})
p.stdin.close(); p.wait()

json.dump(results, open("/tmp/bench-rivals.json", "w"), indent=1)
