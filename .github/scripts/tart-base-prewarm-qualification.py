#!/usr/bin/env python3
"""Qualify real Tart base reuse without writing to the builder's normal store.

The base must already be cached on this builder. A private loopback registry
serves the real GHCR manifests and overlay blobs, but refuses every base blob.
Thus cold must fail and prewarmed must succeed without a hidden base download.
No image is booted or published. Requires macOS 27 and the fleet's Tart build.
"""

import argparse
import collections
import hashlib
import http.server
import json
import os
from pathlib import Path
import platform
import shutil
import signal
import subprocess
import tempfile
import threading
import time
import urllib.parse
import urllib.request


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, help="ghcr.io/tuist/<repo>:tag or @digest")
    parser.add_argument("--runner", required=True, help="ghcr.io/tuist/<repo>:tag or @digest")
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    if platform.system() != "Darwin" or int(platform.mac_ver()[0].split(".")[0]) < 27:
        parser.error("the stacked clone qualification requires macOS 27")

    def interrupted(_signum, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, interrupted)
    version = subprocess.check_output(["tart", "--version"], text=True).strip()
    if version != "2.41.1-tuist.3":
        parser.error(f"expected the fleet's Tart 2.41.1-tuist.3, got {version}")

    args.output.mkdir(parents=True, exist_ok=False)
    tokens = {}

    def fetch(repo, kind, reference):
        if repo not in tokens:
            query = urllib.parse.urlencode({"service": "ghcr.io", "scope": f"repository:{repo}:pull"})
            with urllib.request.urlopen(f"https://ghcr.io/token?{query}", timeout=60) as response:
                tokens[repo] = json.load(response)["token"]
        return urllib.request.urlopen(urllib.request.Request(
            f"https://ghcr.io/v2/{repo}/{kind}/{reference}",
            headers={"Authorization": "Bearer " + tokens[repo],
                     "Accept": "application/vnd.oci.image.manifest.v1+json"},
        ), timeout=60)

    def manifest(image):
        if not image.startswith("ghcr.io/tuist/"):
            parser.error("qualification inputs must be ghcr.io/tuist images")
        name = image.removeprefix("ghcr.io/")
        repo, ref = name.split("@", 1) if "@" in name else name.rsplit(":", 1)
        with fetch(repo, "manifests", ref) as response:
            data = response.read()
        digest = "sha256:" + hashlib.sha256(data).hexdigest()
        if "@" in name and ref != digest:
            raise RuntimeError("manifest digest mismatch")
        return repo, digest, data, json.loads(data)

    base_repo, base_digest, base_data, base = manifest(args.base)
    runner_repo, runner_digest, runner_data, runner = manifest(args.runner)
    disk_type = "application/vnd.cirruslabs.tart.disk.v2"
    base_layers = [layer for layer in base["layers"] if layer["mediaType"] == disk_type]
    runner_base = [layer for layer in runner["layers"] if layer["mediaType"] == disk_type]

    def transport(layers):
        return [(layer["digest"], layer["size"],
                 layer.get("annotations", {}).get("org.cirruslabs.tart.uncompressed-size"),
                 layer.get("annotations", {}).get("org.cirruslabs.tart.uncompressed-content-digest"))
                for layer in layers]

    if not base_layers or transport(base_layers) != transport(runner_base):
        raise RuntimeError("the runner does not use this exact base; refusing a misleading qualification")
    content_digest = runner_base[0]["annotations"]["org.cirruslabs.tart.disk-file-content-digest"]
    blocked = {layer["digest"] for layer in base_layers}
    manifests = {base_digest: base_data, runner_digest: runner_data}
    blobs = {layer["digest"]: (repo, layer["size"])
             for repo, image in [(base_repo, base), (runner_repo, runner)]
             for layer in [image["config"], *image["layers"]]}
    normal_home = Path(os.environ.get("TART_HOME", str(Path.home() / ".tart")))
    source = normal_home / "cache/OCIs/ghcr.io" / base_repo / base_digest
    if not all((source / name).is_file() for name in ["disk.img", "manifest.json", "config.json", "nvram.bin"]):
        raise RuntimeError(f"base must already be cached at {source}; normal store will not be populated or pruned")
    if (source / "manifest.json").read_bytes() != base_data:
        raise RuntimeError("cached base manifest differs from GHCR")

    # Admit even a full extra uncompressed base; never rely on CoW to fit.
    reserve = sum(int(layer["annotations"]["org.cirruslabs.tart.uncompressed-size"]) for layer in base_layers)
    reserve += 8 << 30
    samples = []
    counts = collections.Counter()
    lock = threading.Lock()
    phase = "setup"

    class Registry(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            serve(self, False)

        def do_HEAD(self):
            serve(self, True)

    # Handle only the two immutable manifests and their enumerated blobs.
    def serve(handler, head):
        parts = handler.path.split("/")
        with lock:
            label = phase
        if handler.path in ("/v2/", "/v2"):
            handler.send_response(200)
            handler.end_headers()
            return
        if len(parts) != 6 or parts[1:4] != ["v2", "qualification", "images"]:
            handler.send_error(404)
            return
        kind, digest = parts[4:]
        if kind == "manifests" and digest in manifests:
            data = manifests[digest]
            handler.send_response(200)
            handler.send_header("Content-Type", "application/vnd.oci.image.manifest.v1+json")
            handler.send_header("Docker-Content-Digest", digest)
            handler.send_header("Content-Length", str(len(data)))
            handler.end_headers()
            if not head:
                handler.wfile.write(data)
            return
        if kind != "blobs" or digest not in blobs:
            handler.send_error(404)
            return
        if digest in blocked:
            with lock:
                counts[(label, "blocked_base_requests")] += 1
            handler.send_error(403, "base downloads forbidden by qualification")
            return
        repo, size = blobs[digest]
        try:
            handler.send_response(200)
            handler.send_header("Content-Length", str(size))
            handler.end_headers()
            if not head:
                with fetch(repo, "blobs", digest) as response:
                    while chunk := response.read(1 << 20):
                        handler.wfile.write(chunk)
                        with lock:
                            counts[(label, "served_blob_bytes")] += len(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Registry)
    server.daemon_threads = True
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    host = f"127.0.0.1:{server.server_port}"
    base_ref = f"{host}/qualification/images@{base_digest}"
    runner_ref = f"{host}/qualification/images@{runner_digest}"

    with tempfile.TemporaryDirectory(prefix="tart-base-qualification-") as temporary:
        home = Path(temporary) / "store"
        home.mkdir()
        disk = shutil.disk_usage(home)
        if disk.free - reserve < disk.total * 0.15:
            raise RuntimeError("not enough space for the full-base reserve above the 15% floor")
        env = dict(os.environ, TART_HOME=str(home), TART_NO_AUTO_PRUNE="1")

        def run(name, *command, failure=False):
            nonlocal phase
            phase = name
            started = time.monotonic()
            before = shutil.disk_usage(home).free
            minimum = before
            print(f"{name}: {' '.join(command)}", flush=True)
            with (args.output / f"{name}.log").open("w") as log:
                process = subprocess.Popen(command, env=env, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
                try:
                    while process.poll() is None:
                        minimum = min(minimum, shutil.disk_usage(home).free)
                        if minimum < disk.total * 0.15 or time.monotonic() - started > 900:
                            raise RuntimeError(f"{name}: disk floor or 15-minute command deadline exceeded")
                        time.sleep(0.25)
                finally:
                    if process.poll() is None:
                        os.killpg(process.pid, signal.SIGTERM)
                        try:
                            process.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            os.killpg(process.pid, signal.SIGKILL)
                            process.wait()
            sample = {"phase": name, "exit_code": process.returncode,
                      "seconds": round(time.monotonic() - started, 3),
                      "free_before": before, "free_after": shutil.disk_usage(home).free,
                      "max_observed_extra_bytes": before - minimum}
            with lock:
                sample.update({key: value for (label, key), value in counts.items() if label == name})
            samples.append(sample)
            (args.output / "results.json").write_text(json.dumps({
                "tart": version, "macos": platform.mac_ver()[0], "base": f"ghcr.io/{base_repo}@{base_digest}",
                "runner": f"ghcr.io/{runner_repo}@{runner_digest}", "samples": samples,
            }, indent=2) + "\n")
            print(json.dumps(sample), flush=True)
            if (process.returncode != 0) != failure:
                raise RuntimeError(f"{name}: unexpected exit code; see qualification logs")

        try:
            run("cold-control", "tart", "pull", "--insecure", "--concurrency", "2", runner_ref, failure=True)
            if counts[("cold-control", "blocked_base_requests")] == 0:
                raise RuntimeError("cold control failed for something other than a refused base download")
            shutil.rmtree(home)
            destination = home / "cache/OCIs" / host.replace(":", "%3A") / "qualification/images" / base_digest
            destination.parent.mkdir(parents=True)
            # clonefile, not a hard link: never let Tart modify the real cache.
            run("copy-cached-base", "/bin/cp", "-cR", str(source), str(destination))
            run("prewarm-base", "tart", "pull", "--insecure", "--concurrency", "2", base_ref)
            run("base-gc", "tart", "prune", "--gc")
            if not (destination / "disk.img").is_file():
                raise RuntimeError("the explicitly pulled base did not survive GC")
            run("warm-runner-pull", "tart", "pull", "--insecure", "--concurrency", "2", runner_ref)
            if counts[("warm-runner-pull", "blocked_base_requests")] != 0:
                raise RuntimeError("standalone base was not reused")
            run("clone-runner", "tart", "clone", "--insecure", runner_ref, "qualified-golden")
            content = home / "cache/content/sha256" / content_digest.removeprefix("sha256:")
            if not content.is_file():
                raise RuntimeError("the runner did not install the expected base content")
            run("delete-base-record", "tart", "delete", base_ref)
            run("delete-runner-record", "tart", "delete", runner_ref)
            run("golden-gc", "tart", "prune", "--gc")
            if not content.is_file():
                raise RuntimeError("the cloned golden did not retain its base through GC")
            run("retained-runner-pull", "tart", "pull", "--insecure", "--concurrency", "2", runner_ref)
            if counts[("retained-runner-pull", "blocked_base_requests")] != 0:
                raise RuntimeError("the retained golden did not allow a base-free re-pull")
            run("remove-runner-record", "tart", "delete", runner_ref)
            run("remove-golden", "tart", "delete", "qualified-golden")
            run("final-gc", "tart", "prune", "--gc")
            if content.exists():
                raise RuntimeError("the unused base was not reclaimed")
            print("PASS: real standalone base reuse, stacked clone, GC retention, and final reclamation", flush=True)
        finally:
            server.shutdown()
            server.server_close()
            thread.join()


if __name__ == "__main__":
    main()
