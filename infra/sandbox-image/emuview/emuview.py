"""A live view of one Android emulator, speaking simstream's protocol.

The emulator's gRPC control port (`-grpc`, with `-grpc-use-token`) streams the
display and takes touches, keys and clipboard text. This daemon encodes the
frames to H.264 with ffmpeg's libx264 and serves them over a WebSocket on
127.0.0.1, so the dashboard and `tuist simulator open` show an emulator the way
they show an iOS simulator (infra/simstream/README.md, "Protocol").

    emuview serve --serial emulator-5554 --port 3300 [--scale 1] [--bitrate 12] [--idle-exit 300]

The token viewers present comes from SIMSTREAM_TOKEN. The daemon exits 0 once
no viewer has been connected for --idle-exit seconds or the emulator is gone,
and 3 when the emulator runs without its control port.
"""

import argparse
import asyncio
import glob
import json
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import grpc  # noqa: E402
from websockets.asyncio.server import serve  # noqa: E402

import emulator_controller_pb2 as pb  # noqa: E402
import emulator_controller_pb2_grpc as rpc  # noqa: E402

NO_CONTROL_PORT = 3
MAX_SIDE = 1600
# A frame is sent once the encoder starts the next one, so after this long
# without a new frame the last one is fed again to push it out.
FLUSH_SECONDS = 0.02
FRAME_TYPE_CONFIG, FRAME_TYPE_KEY, FRAME_TYPE_DELTA = 1, 2, 3
KEYS = {"home": "GoHome", "lock": "Power", "back": "GoBack"}


def log(message):
    print(time.strftime("%H:%M:%S"), message, file=sys.stderr, flush=True)


def control_port(serial):
    """The emulator's gRPC port and token, from its discovery file."""
    console = serial.removeprefix("emulator-")
    for path in glob.glob(os.path.expanduser("~/.android/avd/running/pid_*.ini")):
        values = dict(line.rstrip("\n").split("=", 1) for line in open(path) if "=" in line)
        if values.get("port.serial") == console and values.get("grpc.port"):
            return int(values["grpc.port"]), values.get("grpc.token")
    return None, None


def nal_units(data):
    """Splits Annex B data into NAL units, keeping the unfinished last one."""
    starts = [m.end() for m in re.finditer(b"\x00\x00\x01", data)]
    units = []
    for start, end in zip(starts, starts[1:] + [None]):
        if end is None:
            break
        stop = end - 3
        while stop > start and data[stop - 1] == 0:
            stop -= 1
        units.append(data[start:stop])
    rest = data[starts[-1] - 3:] if starts else data
    return units, rest


def avcc_record(sps, pps):
    return (
        bytes([1, sps[1], sps[2], sps[3], 0xFF, 0xE1])
        + len(sps).to_bytes(2, "big") + sps
        + bytes([1]) + len(pps).to_bytes(2, "big") + pps
    )


class Viewer:
    def __init__(self, socket):
        self.socket = socket
        self.queue = asyncio.Queue()
        # Until its first key frame: the encoder restarts for a new viewer,
        # and the old one's last frames may still arrive.
        self.skipping = True
        self.logs = None

    def push(self, kind, payload):
        # A viewer more than three frames behind skips to the next key frame.
        if kind == FRAME_TYPE_DELTA and (self.skipping or self.queue.qsize() > 3):
            self.skipping = True
            return
        if kind == FRAME_TYPE_KEY:
            self.skipping = False
        self.queue.put_nowait(bytes([kind]) + payload)


class Emulator:
    def __init__(self, args):
        self.args = args
        port, token = control_port(args.serial)
        if port is None:
            log("The emulator runs without its gRPC control port.")
            sys.exit(NO_CONTROL_PORT)
        self.channel = grpc.aio.insecure_channel(
            f"127.0.0.1:{port}", options=[("grpc.max_receive_message_length", 64 << 20)]
        )
        self.metadata = [("authorization", f"Bearer {token}")] if token else []
        self.stub = rpc.EmulatorControllerStub(self.channel)
        self.viewers = set()
        self.idle_since = time.monotonic()
        self.width = self.height = None
        self.frame = None
        self.frame_seq = 0
        self.streaming = None
        self.encoding = None
        # Set by a new frame and by a new viewer, which restarts the encoder.
        self.restart = False
        self.wake = asyncio.Event()

    async def screen_size(self):
        image = await self.stub.getScreenshot(pb.ImageFormat(format=pb.ImageFormat.PNG), metadata=self.metadata)
        width, height = image.format.width, image.format.height
        factor = min(1.0, MAX_SIDE / max(width, height)) * self.args.scale
        self.device_size = (width, height)
        return int(width * factor) // 2 * 2, int(height * factor) // 2 * 2

    # Video runs only while someone watches.
    def watch(self):
        if self.streaming is None:
            self.streaming = asyncio.create_task(self.stream())
            self.encoding = asyncio.create_task(self.encode())
        self.restart = True
        self.wake.set()

    async def stream(self):
        image_format = pb.ImageFormat(format=pb.ImageFormat.RGB888, width=self.width, height=self.height)
        async for image in self.stub.streamScreenshot(image_format, metadata=self.metadata):
            if len(image.image) != self.width * self.height * 3:
                continue
            self.frame = image.image
            self.frame_seq += 1
            self.wake.set()

    def ffmpeg_args(self):
        bitrate = self.args.bitrate
        return [
            "ffmpeg", "-nostdin", "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgb24",
            "-s", f"{self.width}x{self.height}", "-r", "30", "-i", "-",
            "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-profile:v", "main",
            "-pix_fmt", "yuv420p", "-b:v", f"{bitrate / 2}M", "-maxrate", f"{bitrate}M", "-bufsize", f"{bitrate}M",
            "-x264-params", "aud=1:keyint=60:repeat-headers=1", "-flush_packets", "1", "-f", "h264", "-",
        ]

    async def encode(self):
        while True:
            self.restart = False
            while self.frame is None:
                await self.wake.wait()
                self.wake.clear()
            process = await asyncio.create_subprocess_exec(
                *self.ffmpeg_args(), stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE
            )
            reader = asyncio.create_task(self.read(process.stdout))
            try:
                await self.feed(process.stdin)
            finally:
                reader.cancel()
                if process.returncode is None:
                    process.kill()
                await process.wait()

    async def feed(self, stdin):
        # A new viewer's encoder starts on the current picture, fed twice so
        # its key frame goes out at once.
        sent, flushed = self.frame_seq, False
        stdin.write(self.frame + self.frame)
        await stdin.drain()
        while not self.restart:
            if self.frame_seq == sent:
                try:
                    await asyncio.wait_for(self.wake.wait(), None if flushed else FLUSH_SECONDS)
                except TimeoutError:
                    stdin.write(self.frame)
                    await stdin.drain()
                    flushed = True
                    continue
                self.wake.clear()
            if not self.restart and self.frame_seq != sent:
                sent, flushed = self.frame_seq, False
                stdin.write(self.frame)
                await stdin.drain()

    async def read(self, stdout):
        buffer, unit, config = b"", [], None
        while chunk := await stdout.read(65536):
            units, buffer = nal_units(buffer + chunk)
            for nal in units:
                kind = nal[0] & 0x1F
                if kind == 9 and unit:
                    config = self.send(unit, config)
                    unit = []
                elif kind != 9:
                    unit.append(nal)

    def send(self, unit, config):
        sps = next((n for n in unit if n[0] & 0x1F == 7), None)
        pps = next((n for n in unit if n[0] & 0x1F == 8), None)
        if sps and pps and (sps, pps) != config:
            config = (sps, pps)
            for viewer in self.viewers:
                viewer.push(FRAME_TYPE_CONFIG, avcc_record(sps, pps))
        slices = [n for n in unit if n[0] & 0x1F in (1, 5)]
        if not slices or config is None:
            return config
        kind = FRAME_TYPE_KEY if any(n[0] & 0x1F == 5 for n in slices) else FRAME_TYPE_DELTA
        payload = b"".join(len(n).to_bytes(4, "big") + n for n in slices)
        for viewer in self.viewers:
            viewer.push(kind, payload)
        return config

    # Input: viewers send 0 to 1 coordinates; the emulator takes its display's pixels.
    async def handle(self, viewer, message):
        kind = message.get("t")
        if kind == "touch":
            width, height = self.device_size
            phase = message.get("p", 0)
            touches = []
            for index, (x, y) in enumerate([(message.get("x"), message.get("y")), (message.get("x2"), message.get("y2"))]):
                if x is None or y is None:
                    continue
                touches.append(pb.Touch(
                    x=round(min(max(x, 0), 1) * (width - 1)), y=round(min(max(y, 0), 1) * (height - 1)),
                    identifier=index, pressure=0 if phase == 2 else 1, expiration=pb.Touch.NEVER_EXPIRE,
                ))
            await self.stub.sendTouch(pb.TouchEvent(touches=touches), metadata=self.metadata)
        elif kind == "key":
            event = pb.KeyboardEvent.keydown if message.get("d") else pb.KeyboardEvent.keyup
            await self.key(event, keyCode=0x070000 | int(message["u"]), codeType=pb.KeyboardEvent.Usb)
        elif kind == "button":
            if message.get("b") not in KEYS:
                raise ValueError(f"Unknown button {message.get('b')!r}.")
            event = pb.KeyboardEvent.keydown if message.get("d") else pb.KeyboardEvent.keyup
            await self.key(event, key=KEYS[message["b"]])
        elif kind == "text":
            await self.key(pb.KeyboardEvent.keypress, text=str(message["s"]))
        elif kind == "paste":
            await self.stub.setClipboard(pb.ClipData(text=str(message["s"])), metadata=self.metadata)
            await self.adb("shell", "input", "keyevent", "KEYCODE_PASTE")
        elif kind == "appswitcher":
            await self.key(pb.KeyboardEvent.keypress, key="AppSwitch")
        elif kind == "logs":
            await self.follow_logs(viewer, message.get("app"))
        elif kind in ("shake", "rotate"):
            raise ValueError(f"{kind} isn't supported on Android emulators yet.")
        else:
            raise ValueError(f"Unknown message {kind!r}.")

    async def key(self, event, **fields):
        await self.stub.sendKey(pb.KeyboardEvent(eventType=event, **fields), metadata=self.metadata)

    async def adb(self, *args):
        process = await asyncio.create_subprocess_exec(
            "adb", "-s", self.args.serial, *args, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL
        )
        out, _ = await process.communicate()
        return out.decode(errors="replace")

    async def follow_logs(self, viewer, app):
        if viewer.logs:
            viewer.logs.cancel()
            viewer.logs = None
        if not app:
            return
        if not re.fullmatch(r"[A-Za-z0-9._]+", app):
            raise ValueError("Unknown app.")
        match = re.search(rf"^package:{re.escape(app)} uid:(\d+)", await self.adb("shell", "pm", "list", "packages", "-U", app), re.M)
        if not match:
            raise ValueError(f"{app} isn't installed.")
        viewer.logs = asyncio.create_task(self.stream_logs(viewer, match.group(1)))

    async def stream_logs(self, viewer, uid):
        process = await asyncio.create_subprocess_exec(
            "adb", "-s", self.args.serial, "logcat", "-v", "threadtime", f"--uid={uid}", "-T", "1",
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
        )
        try:
            while line := await process.stdout.readline():
                viewer.queue.put_nowait(json.dumps({"log": line.decode(errors="replace")}))
            viewer.queue.put_nowait(json.dumps({"logs": "ended"}))
        finally:
            if process.returncode is None:
                process.kill()

    async def serve_viewer(self, socket):
        viewer = Viewer(socket)
        self.viewers.add(viewer)
        self.watch()
        viewer.queue.put_nowait(json.dumps({"orientation": "portrait"}))
        sender = asyncio.create_task(self.send_to(viewer))
        try:
            async for raw in socket:
                try:
                    message = json.loads(raw)
                except ValueError:
                    message = None
                if not isinstance(message, dict):
                    log("A malformed message was dropped.")
                    continue
                ack = message.get("id")
                try:
                    await self.handle(viewer, message)
                    reply = {"ack": ack, "ok": True}
                except (ValueError, KeyError, TypeError, grpc.aio.AioRpcError) as error:
                    reply = {"ack": ack, "ok": False, "error": str(getattr(error, "details", lambda: None)() or error)}
                if ack is not None:
                    viewer.queue.put_nowait(json.dumps(reply))
        finally:
            sender.cancel()
            if viewer.logs:
                viewer.logs.cancel()
            self.viewers.discard(viewer)
            if not self.viewers:
                self.idle_since = time.monotonic()
                for task in (self.streaming, self.encoding):
                    if task:
                        task.cancel()
                self.streaming = self.encoding = None
                self.frame = None

    async def send_to(self, viewer):
        while True:
            await viewer.socket.send(await viewer.queue.get())


def authorize(token):
    def process_request(connection, request):
        offered = [p.strip() for p in request.headers.get("Sec-WebSocket-Protocol", "").split(",")]
        if request.headers.get("Authorization") == f"Bearer {token}" or f"token.{token}" in offered:
            return None
        return connection.respond(401, "Unauthorized\n")

    def select_subprotocol(connection, subprotocols):
        return f"token.{token}" if f"token.{token}" in subprotocols else None

    return process_request, select_subprotocol


async def main(args):
    token = os.environ.get("SIMSTREAM_TOKEN")
    if not token:
        log("SIMSTREAM_TOKEN is not set.")
        return 1
    emulator = Emulator(args)
    try:
        emulator.width, emulator.height = await emulator.screen_size()
    except grpc.aio.AioRpcError as error:
        log(f"The emulator's control port did not answer: {error.details()}")
        return 0 if error.code() == grpc.StatusCode.UNAVAILABLE else 1
    process_request, select_subprotocol = authorize(token)
    async with serve(
        emulator.serve_viewer, "127.0.0.1", args.port, process_request=process_request,
        select_subprotocol=select_subprotocol, compression=None, max_size=1 << 20,
    ):
        print(json.dumps({"port": args.port, "width": emulator.width, "height": emulator.height}), flush=True)
        while True:
            await asyncio.sleep(5)
            if not emulator.viewers and time.monotonic() - emulator.idle_since > args.idle_exit:
                log("No viewer for the idle limit; exiting.")
                return 0
            if emulator.streaming and emulator.streaming.done() and not emulator.streaming.cancelled():
                log(f"The emulator's screen stream ended: {emulator.streaming.exception()}")
                return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(prog="emuview")
    commands = parser.add_subparsers(dest="command", required=True)
    serve_command = commands.add_parser("serve")
    serve_command.add_argument("--serial", required=True)
    serve_command.add_argument("--port", type=int, required=True)
    serve_command.add_argument("--scale", type=float, default=1.0)
    serve_command.add_argument("--bitrate", type=float, default=12)
    serve_command.add_argument("--idle-exit", type=int, default=300)
    commands.add_parser("check")
    parsed = parser.parse_args()
    if parsed.command == "check":
        print("ok")
        sys.exit(0)
    sys.exit(asyncio.run(main(parsed)))
