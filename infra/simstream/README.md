# simstream

A live view of one booted iOS simulator, run inside a simulator Mac. It captures the
framebuffer through SimulatorKit's screen callbacks (IOSurface, no copy), encodes it with
the VM's hardware H.264 encoder, and serves it over a WebSocket on `127.0.0.1`. The same
socket takes touch, key and button input, which goes to `dtuhidd`, the CoreDevice HID
service Xcode 27 uses. AXe sends through `dtuhidd` too, so the two don't shadow each
other's input the way legacy Indigo HID clients (such as serve-sim) do.

Status: prototype. Findings and the MVP plan:
https://ampcode.com/artifacts/live-cloud-simulator-streaming-2a24548a-e0ba-4b4c-8bcc-8d6e614a4f8a

## Run

```sh
swift build -c release
.build/release/simstream serve --udid <udid> [--device-set <path>] [--port 3300] \
  [--token <t>] [--scale 1.0] [--bitrate 5] [--fps 60] [--idle-exit <seconds>]
.build/release/simstream tap --udid <udid> <x> <y>   # x, y from 0 to 1
```

`serve` prints `{"port","token","width","height"}` on stdout once it listens. The token
can come from `SIMSTREAM_TOKEN` instead of `--token`, which keeps it out of `ps`.
`--idle-exit` ends the daemon once no viewer has been connected for that long. `SIMSTREAM_TRACE=1` logs, per
touch, when the framebuffer changed and when the encoder emitted that frame.

## Engine

`SimEngine` is the library the resident helper links: one `Device` per booted simulator holds
the dtuhidd connection, the framebuffer and the accessibility bridge open. Coordinates are
points, like AXe's; `describeUI` returns AXe's `describe-ui --minimal-keys` shape (plus
`subrole`). `simstream engine --udid <udid> [--device-set <path>]` exposes it as JSON lines
on stdin and stdout, for tests and `tools/bench.sh`:

```
{"id":1,"op":"tap","label":"General"}    → {"id":1,"ok":true,"ms":145.0,"element":{...}}
```

Ops: `ping`, `screen`, `tap` (`x`/`y`, or `label`/`axId`), `swipe`, `touch`, `key`, `button`,
`type`, `describe_ui` (`fresh`), `find` (`label`, `axId` or `x`/`y`), `settle` (`quietMs`),
`screenshot` (`format`, `scale`, `quality`, `path`) and `cancel` (`target`, an op's `id`; all
when absent). Each op takes `deadlineMs` (default 5000). An op stops within about 2 ms when it
is cancelled or stdin closes, and a cancelled hold or swipe lifts its finger first. Errors carry
a `code`: `device_not_found`, `device_not_booted`, `input_unavailable`, `element_not_found`,
`ambiguous` and `element_disabled` (both with `candidates`), `timeout`, `cancelled`.

A tap by `label` or `axId` waits, up to its deadline, until exactly one match is on screen,
enabled and not moving, so callers need no `settle` after a launch or a push. Matches stacked on
one spot (a cell and the button inside it) count as one, and the smallest is tapped.

The accessibility tree is read breadth first with each level's requests sent together, one
multiple-attribute translator request per element, as idb's `AXRawTranslationReader` (MIT)
does, as client type 3: types 0 and 1 get VoiceOver's flattened tree instead of the automation
tree AXe reads. The tree matches AXe's node for node, including tab bars (Photos, Health).
A read is cached until the screen draws a new frame or input is sent; `fresh` skips the cache.

`tools/bench-rivals.py <udid>` times the same verbs through AXe, baguette, agent-device and the
engine.

## Agent

`SIMSTREAM_TOKEN=<t> simstream agent --udid <udid> --device-set <path> --control-port <port>`
is the resident helper a cloud simulator's launch agent runs (`Tuist.Sandboxes.Devices` installs
it, `Tuist.Sandboxes.SimulatorHelper` talks to it through the port relay). It holds a
`SimEngine.Device` open and serves no video. A WebSocket message is a batch,
`{"id":7,"ops":[{"op":"tap","label":"Sign in"},{"op":"describe_ui"}]}`, run in order until an
op fails; ops are `tap` (`x`/`y`, or `label`/`id` with `wait_ms`), `swipe`, `type`, `key`,
`button`, `describe_ui` and `settle` (`quiet_ms`, `timeout_ms`). The reply holds each op's
result and, on failure, `error` with `code`, `message` and the op's `index`. `{"cancel":true}`
cancels the running op; closing the connection cancels it and everything queued. The agent exits
0 when its device is gone or shut down, so launchd (`KeepAlive` on failure only) leaves it.
`simstream capabilities` prints `agent` so the install script can tell this build from older ones.

## Display

`SIMSTREAM_TOKEN=<t> simstream display [--port 3290] [--bitrate 16] [--fps 60] [--idle-exit <seconds>]`
streams the Mac's whole main display instead of a simulator: a macOS sandbox's Screen tab,
`tuist sandbox screen` and the `open_sandbox_view` MCP tool (`Tuist.Sandboxes.DesktopView`). ScreenCaptureKit captures the
display at its native pixels (2560x1600 on a sandbox) without the cursor, since the viewer's own
pointer stands in for it, and sends a frame only when the screen changed, so an idle desktop costs about 0.5 Mbit/s. The
capture restarts when the display's size changes. It prints `{"port","token","width","height","input"}`;
`input` is false when macOS refuses to post events (`CGPreflightPostEventAccess`), as it does for
a process without Accessibility approval. Sandbox commands have it without a prompt.
`simstream capabilities --all` lists `display`, which the server checks before starting it.

Video and authentication are those of the simulator view. Input is its own set of JSON
messages, posted as CGEvents (`SimstreamCore/DesktopInput.swift`):

- `{"t":"mouse","x":0.5,"y":0.6,"p":0,"b":0}`: `p` as for touches (1 without a button pressed
  only moves the pointer); `b` the DOM's button numbering, 0 left, 1 middle, 2 right. Double
  clicks are counted from the Mac's double-click interval.
- `{"t":"scroll","x":0.5,"y":0.6,"dx":0,"dy":120}`: pixels, signed as a browser's wheel event's.
- `{"t":"key","u":4,"d":true}`: HID usage as for simulators, plus F1-F12 and both Command keys.
  Modifier keys are held until their key up; every event carries exactly the held modifiers,
  and navigation keys the Fn flag a Mac keyboard adds.
- `{"t":"text","s":"héllo 👋"}`: Unicode key events, so any character types whatever the
  keyboard layout.
- `{"t":"paste","s":"…"}`: put on the Mac's pasteboard, then Cmd+V.

Measured through the production port gateway from western Europe on a 2560x1600 sandbox: a
click to the first changed frame takes 53 ms at the median, 56 ms at p90 (2026-12-19).

## Protocol

Clients authenticate with `Authorization: Bearer <token>`, or, from a browser, the
WebSocket subprotocol `token.<token>`.

Server to client, binary `[type][payload]`: `1` avcC record (sent before the first frame
and whenever the parameter sets change), `2` key frame, `3` delta frame. Frames are AVCC
(4-byte big-endian NAL lengths), which WebCodecs and `AVSampleBufferDisplayLayer` take
directly. A viewer more than three frames behind skips frames until the next key frame.
A viewer that sends `{"t":"hello","timestamps":true}` gets `4` key frame and `5` delta frame
instead, whose payload starts with the frame's capture time on the daemon's clock, in
microseconds as a big-endian UInt64. Both viewers show those frames on the display's refresh,
spaced as they were captured, behind a jitter buffer of at most 60 ms: through the ports gateway,
a tenth of frames arrived 65 ms or more later than the fastest, and shown on arrival they made a
scroll stutter (2026-12-18).
The stream is H.264 High without frame reordering, which the VM's encoder accepts. Measured with the
lat.mjs flip page, it carried the same taps in about 40% fewer bytes than Constrained Baseline,
with no added latency. A changed frame is sent again 20 ms later, unless another frame came first,
because VideoToolbox holds the last frame of an animation until the next one arrives. That flush and the touches
`ts` holds back wait on strict timers without leeway (`wait(untilMs:)`): on the rack's VMs, `usleep` overslept
21 ms at the median and 81 ms at p90, and ordinary timers as much, while strict ones stayed under 8 ms.

Client to server, JSON text:

- `{"t":"touch","x":0.5,"y":0.6,"p":0}`: `p` is 0 start, 1 move, 2 end; `x2`/`y2` add a second finger. `ts`, when
  the viewer sent the touch in milliseconds on its own clock, applies its touches spaced as they were sent rather than
  as the network delivered them (`InputPacer`, up to 50 ms behind the fastest delivery of the last two seconds): a
  drag follows the finger, so moves handed over together would make the list stand still and then jump.
- `{"t":"key","u":4,"d":true}`: HID keyboard usage (page 0x07), down or up.
- `{"t":"button","b":"home"|"lock","d":true}`
- `{"t":"text","s":"Hi!"}`: typed as US keyboard strokes. A character no key types (such
  as "é" or an emoji) fails the whole message, and nothing is typed; send it as paste.
- `{"t":"paste","s":"café"}`: set with `simctl pbcopy`, then Cmd+V. iOS asks the user to
  allow a paste from outside the app.
- `{"t":"shake"}`: what Simulator's Device > Shake does (posts `com.apple.UIKit.SimulatorShake`).
- `{"t":"appswitcher"}`: Home pressed twice.
- `{"t":"rotate","dir":"left"|"right"}`: turns the device through `dtmotiond`, the service
  behind Simulator's Rotate Left and Rotate Right. The daemon sets the orientation the turn
  ends in: `dtmotiond`'s relative rotate leaves the interface unturned on a simulator that
  booted in the `unknown` orientation, which counts as portrait.
- `{"t":"logs","app":"dev.tuist.app"}`: streams that app's log to this viewer, filtered to its
  own process as `tuist simulator logs` does, until `{"t":"logs","app":null}`, another
  `logs` message or the viewer leaving.

Coordinates outside 0 to 1 are clamped to the screen's edge. Inputs run one at a time in
arrival order. A message with `"id":n` gets `{"ack":n,"ok":true}` once `dtuhidd` has taken
it (or, for shake, rotate and logs, once it was done), or
`{"ack":n,"ok":false,"error":"..."}`. A malformed message is logged and dropped.

Server to client, text JSON besides acks:

- `{"orientation":"portrait"|"landscapeLeft"|"landscapeRight"|"portraitUpsideDown"}`: sent to
  a viewer when it joins and to every viewer after a rotation. The framebuffer stays
  portrait and draws a turned app on its side, as a real iPhone's panel does, so a viewer
  turns the picture (landscapeLeft by −90°, landscapeRight by +90°) and maps touches back.
- `{"log":"<lines>"}`: whole lines of the app's log in `log stream --style compact` form.
- `{"logs":"ended"}`: the log stream ended on its own, such as when the simulator shut down.

The daemon rebuilds its encoder when the framebuffer changes size, reconnects to `dtuhidd`
when the connection drops, and exits with status 0 when the simulator stops being booted (so a launchd KeepAlive on failure does not restart it),
so whoever started it starts a new one for the next boot.

`swift test` covers the protocol parsing, the key map and the avcC record
(`Sources/SimstreamCore`, no simulator needed).

`tools/lat.mjs` measures tap to first changed frame against a page that flips black and
white on `touchstart`.

## Network recorder

`network/` builds `libTuistNetwork.dylib` (`network/build.sh <output>`), which the runner image installs at
`/opt/simstream/libTuistNetwork.dylib`. It is not part of simstream: the server's create script sets
`DYLD_INSERT_LIBRARIES` and `TUIST_NETWORK_DIR` in one new device's launchd environment (`simctl spawn <udid>
launchctl setenv`), so every app launched on that device, and only there, loads it. It loads only into apps under
`/data/Containers/Bundle/Application`, registers an `NSURLProtocol` on the shared and every new session
configuration, and replays each request through its own session, appending a start line and an end line per request
to `$TUIST_NETWORK_DIR/requests.jsonl`. A `full` file there adds headers and bodies (under `bodies/`, 1 MB each);
a `paused` file stops recording. Background sessions, streamed uploads and delegates that handle auth challenges,
such as certificate pinning, pass through unrecorded so the app behaves as without it. The server reads and exports
the log (`server/lib/tuist/sandboxes/devices.ex`, `@network_py`).

## Private APIs

simstream reaches CoreSimulator and SimulatorKit through the Objective-C runtime (never
linked, since Xcode 27 moved SimulatorKit), and `dtuhidd` through the private
`xpc_endpoint_create_mach_port_4sim` and `xpc_connection_enable_sim2host_4sim` symbols.
Check it against every new Xcode before it reaches the runner image. The approach follows
serve-sim (Apache-2.0) and IDBKit's DTUHID transport (MIT); neither is linked or copied.
