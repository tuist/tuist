#!/usr/bin/env python3
"""Checks simstream against the selected Xcode on a runner image, the way a
cloud simulator's Mac uses it: boots an iPhone in a device set of its own, then

  1. through `simstream engine` (the resident helper's engine: dtuhidd input
     and the accessibility bridge) taps Settings on the home screen and waits
     for its General row, so a tap that never lands fails;
  2. through `simstream serve` (the live view: SimulatorKit's framebuffer and
     the hardware encoder) waits for the avcC record and a key frame, then
     sends a touch and waits for dtuhidd's ack.

Both rely on private SimulatorKit and dtuhidd APIs, so a new Xcode can break
them while simstream still loads CoreSimulator, which is all the image bake
checks. Exits 0 when both work, 1 naming what broke, and cleans up the device.
Stdlib only, since the image has no third-party Python packages.

Usage: simstream-check.py [--simstream /opt/simstream/simstream]
"""
import base64
import json
import os
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time

SIMSTREAM = "/opt/simstream/simstream"


class CheckError(Exception):
    pass


def run(*args, timeout=120):
    result = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    if result.returncode != 0:
        raise CheckError(f"{' '.join(args[:4])} exited {result.returncode}: {result.stderr.strip()[-500:]}")
    return result.stdout


def simctl(device_set, *args, timeout=120):
    return run("xcrun", "simctl", "--set", device_set, *args, timeout=timeout)


def newest_iphone():
    """The newest available iOS runtime and the iPhone cloud simulators default
    to (Tuist.Sandboxes.Simulators' @default_device), else its last iPhone."""
    runtimes = json.loads(run("xcrun", "simctl", "list", "runtimes", "-j"))["runtimes"]
    ios = [r for r in runtimes if r.get("isAvailable") and r.get("platform") == "iOS"]
    if not ios:
        raise CheckError("the selected Xcode lists no available iOS runtime")
    runtime = ios[-1]
    phones = [t for t in runtime.get("supportedDeviceTypes", []) if t.get("productFamily") == "iPhone"]
    if not phones:
        raise CheckError(f"{runtime['name']} runs no iPhone")
    default = [t for t in phones if t.get("name") == "iPhone 18 Pro"]
    return runtime, (default or phones)[-1]


def check_engine(udid, device_set):
    """Taps Settings on the home screen and waits for its General row."""
    engine = subprocess.Popen(
        [SIMSTREAM, "engine", "--udid", udid, "--device-set", device_set],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        # The engine announces it opened the device before it reads any op.
        line = engine.stdout.readline()
        if not line or not json.loads(line).get("ready"):
            raise CheckError(f"simstream engine did not open the device: {line.strip() or engine.stderr.read()[-500:]}")
        ops = [
            {"id": 1, "op": "ping"},
            {"id": 2, "op": "describe_ui", "fresh": True, "deadlineMs": 30000},
            {"id": 3, "op": "tap", "label": "Settings", "deadlineMs": 30000},
            {"id": 4, "op": "tap", "label": "General", "deadlineMs": 20000},
        ]
        for op in ops:
            engine.stdin.write(json.dumps(op) + "\n")
            engine.stdin.flush()
            line = engine.stdout.readline()
            if not line:
                raise CheckError(f"simstream engine exited at {op['op']}: {engine.stderr.read()[-500:]}")
            reply = json.loads(line)
            if not reply.get("ok"):
                raise CheckError(f"simstream engine {json.dumps(op)} failed: {json.dumps(reply.get('error', reply))}")
            print(f"engine {op['op']}: ok in {reply.get('ms', '?')} ms")
    finally:
        engine.stdin.close()
        try:
            engine.wait(timeout=10)
        except subprocess.TimeoutExpired:
            engine.kill()


def recv_exact(sock, n):
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise CheckError("simstream closed the WebSocket")
        data += chunk
    return data


def read_frame(sock):
    """One unfragmented server frame (unmasked): (opcode, payload)."""
    first, second = recv_exact(sock, 2)
    length = second & 0x7F
    if length == 126:
        length = struct.unpack(">H", recv_exact(sock, 2))[0]
    elif length == 127:
        length = struct.unpack(">Q", recv_exact(sock, 8))[0]
    return first & 0x0F, recv_exact(sock, length)


def send_text(sock, text):
    payload = text.encode()
    mask = os.urandom(4)
    header = bytes([0x81])
    if len(payload) < 126:
        header += bytes([0x80 | len(payload)])
    else:
        header += bytes([0x80 | 126]) + struct.pack(">H", len(payload))
    sock.sendall(header + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))


def check_stream(udid, device_set):
    """Waits for the avcC record and a key frame, then a touch's ack."""
    token = base64.urlsafe_b64encode(os.urandom(18)).decode()
    # serve echoes --port rather than the port it bound, so pick a free one here.
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
    serve = subprocess.Popen(
        [SIMSTREAM, "serve", "--udid", udid, "--device-set", device_set, "--port", str(port), "--idle-exit", "30"],
        env={**os.environ, "SIMSTREAM_TOKEN": token},
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        line = serve.stdout.readline()
        if not line:
            raise CheckError(f"simstream serve exited before it listened: {serve.stderr.read()[-500:]}")
        json.loads(line)
        sock = socket.create_connection(("127.0.0.1", port), timeout=30)
        key = base64.b64encode(os.urandom(16)).decode()
        sock.sendall(
            (
                f"GET / HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\nAuthorization: Bearer {token}\r\n\r\n"
            ).encode()
        )
        response = b""
        while b"\r\n\r\n" not in response:
            response += recv_exact(sock, 1)
        status = response.split(b"\r\n", 1)[0].decode()
        if " 101 " not in status:
            raise CheckError(f"simstream refused the WebSocket: {status}")

        started = time.monotonic()
        counts = {"avcc": 0, "key": 0, "delta": 0}
        touched = False
        while time.monotonic() - started < 60:
            opcode, payload = read_frame(sock)
            if opcode == 0x8:
                raise CheckError(f"simstream closed the WebSocket after {counts}")
            if opcode == 0x2 and payload:
                kind = {1: "avcc", 2: "key", 4: "key", 3: "delta", 5: "delta"}.get(payload[0])
                if kind:
                    counts[kind] += 1
                if counts["avcc"] and counts["key"] and not touched:
                    print(f"stream: first key frame after {time.monotonic() - started:.1f} s")
                    send_text(sock, json.dumps({"t": "touch", "x": 0.5, "y": 0.5, "p": 0}))
                    send_text(sock, json.dumps({"t": "touch", "x": 0.5, "y": 0.5, "p": 2, "id": 1}))
                    touched = True
            elif opcode == 0x1:
                message = json.loads(payload)
                if message.get("ack") == 1:
                    if not message.get("ok"):
                        raise CheckError(f"simstream refused the touch: {message.get('error')}")
                    print(f"stream: touch acked, {counts}")
                    return
        raise CheckError(f"no {'touch ack' if touched else 'key frame'} within 60 s: {counts}")
    finally:
        serve.terminate()
        try:
            serve.wait(timeout=10)
        except subprocess.TimeoutExpired:
            serve.kill()


def main():
    global SIMSTREAM
    if "--simstream" in sys.argv:
        SIMSTREAM = sys.argv[sys.argv.index("--simstream") + 1]
    device_set = tempfile.mkdtemp(prefix="simstream-check-")
    udid = None
    try:
        runtime, phone = newest_iphone()
        udid = simctl(device_set, "create", "simstream-check", phone["identifier"], runtime["identifier"]).strip()
        print(f"booting {phone['name']} on {runtime['name']} ({udid})")
        simctl(device_set, "boot", udid)
        simctl(device_set, "bootstatus", udid, "-b", timeout=300)
        check_engine(udid, device_set)
        check_stream(udid, device_set)
        return 0
    except (CheckError, subprocess.TimeoutExpired) as error:
        print(f"simstream check failed: {error}", file=sys.stderr)
        return 1
    finally:
        if udid:
            subprocess.run(["xcrun", "simctl", "--set", device_set, "shutdown", udid], capture_output=True, timeout=120)
            subprocess.run(["xcrun", "simctl", "--set", device_set, "delete", udid], capture_output=True, timeout=120)
        shutil.rmtree(device_set, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
