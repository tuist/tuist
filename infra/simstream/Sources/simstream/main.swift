// simstream: live view of one booted simulator. Captures the framebuffer through SimulatorKit,
// encodes it with hardware H.264 and serves it over a WebSocket on 127.0.0.1, which also takes
// touch, key, button, text and paste input and sends it through dtuhidd, the HID path AXe uses.
// See README.md for options and the protocol.
import CoreVideo
import Foundation
import SimstreamCore

var opts: [String: String] = [:]
var positional: [String] = []
do {
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let a = it.next() {
        if a.hasPrefix("--") { opts[String(a.dropFirst(2))] = it.next() ?? "" } else { positional.append(a) }
    }
}
guard let command = positional.first, let udid = opts["udid"] else {
    log("usage: simstream serve|tap --udid <udid> [options]")
    exit(2)
}
let deviceSet = opts["device-set"]
guard let device = Sim.device(udid: udid, deviceSet: deviceSet) else {
    log("device \(udid) not found")
    exit(1)
}

let hidLock = NSLock()
var hidConnection: DTUHID?
func hid() throws -> DTUHID {
    hidLock.lock(); defer { hidLock.unlock() }
    if let hidConnection, !hidConnection.dead { return hidConnection }
    let h = try DTUHID.connect(device: device)
    hidConnection = h
    return h
}

/// Puts `text` on the simulator's pasteboard.
func setPasteboard(_ text: String) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    p.arguments = ["simctl"] + (deviceSet.map { ["--set", $0] } ?? []) + ["pbcopy", udid]
    // Without a UTF-8 locale simctl reads stdin as Mac Roman: "café" arrived as "cafÃ©".
    p.environment = ProcessInfo.processInfo.environment.merging(["LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]) { _, new in new }
    let pipe = Pipe()
    p.standardInput = pipe
    try p.run()
    pipe.fileHandleForWriting.write(Data(text.utf8))
    try pipe.fileHandleForWriting.close()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw err("simctl pbcopy exited \(p.terminationStatus)") }
}

func press(_ h: DTUHID, _ usage: UInt64, shift: Bool = false, command: Bool = false) {
    if command { h.key(KeyMap.leftCommand, down: true) }
    if shift { h.key(KeyMap.leftShift, down: true) }
    h.key(usage, down: true)
    h.key(usage, down: false)
    if shift { h.key(KeyMap.leftShift, down: false) }
    if command { h.key(KeyMap.leftCommand, down: false) }
}

/// Called with every touch start, for SIMSTREAM_TRACE.
var onTouchStart: (() -> Void)?

/// Sends one input. Throws for input that can't be sent, such as text with a character no key
/// types; nothing of that input is sent then.
func send(_ input: Input) throws {
    switch input {
    case let .touch(x, y, second, phase):
        if phase == .start { onTouchStart?() }
        try hid().touch(x, y, x2: second?.x, y2: second?.y, phase: phase.rawValue)
    case let .key(usage, down):
        try hid().key(usage, down: down)
    case let .button(button, down):
        try hid().button(page: button.usage.page, usage: button.usage.code, down: down)
    case let .text(text):
        let strokes: [KeyMap.Stroke]
        switch KeyMap.strokes(for: text) {
        case let .success(s): strokes = s
        case let .failure(e): throw err("no key types \"\(e.character)\"; send it as paste")
        }
        let h = try hid()
        for s in strokes { press(h, s.usage, shift: s.shift) }
    case let .paste(text):
        try setPasteboard(text)
        press(try hid(), KeyMap.v, command: true)
    }
}

switch command {
case "tap":
    guard positional.count == 3, let x = Double(positional[1]), let y = Double(positional[2]) else { exit(2) }
    let h = try hid()
    let t = nowMs()
    h.touch(x, y, phase: 0)
    h.touch(x, y, phase: 2)
    let ok = h.barrier(timeout: 2)
    print(String(format: "{\"ok\":%@,\"ms\":%.2f}", ok ? "true" : "false", nowMs() - t))
    usleep(400_000) // let dtuhidd deliver before the connection closes

case "serve":
    let port = UInt16(opts["port"] ?? "3300")!
    // SIMSTREAM_TOKEN keeps the token out of `ps`, which every process on the Mac can read.
    let token = ProcessInfo.processInfo.environment["SIMSTREAM_TOKEN"] ?? opts["token"] ?? UUID().uuidString
    // Exits once no viewer has been connected for this many seconds, so a view nobody
    // watches stops holding the Mac. 0 (the default) never exits.
    let idleExit = Double(opts["idle-exit"] ?? "0") ?? 0
    let scale = Double(opts["scale"] ?? "1") ?? 1
    let fps = Int(opts["fps"] ?? "60") ?? 60
    let bitrate = Double(opts["bitrate"] ?? "5") ?? 5

    // Inputs run one at a time in arrival order, so a paste that waits for simctl can't be
    // overtaken by the keys typed after it.
    let inputQueue = DispatchQueue(label: "input", qos: .userInteractive)
    let server = try Server(port: port, token: token) { data, reply in
        inputQueue.async {
            let message: InputMessage
            do { message = try InputMessage.parse(data) } catch {
                log("[input] rejected: \(error)")
                return
            }
            do {
                try send(message.input)
                guard let id = message.id else { return }
                try hid().barrier { ok in
                    if !ok { hidLock.lock(); hidConnection = nil; hidLock.unlock() }
                    reply(ackJSON(id: id, ok: ok))
                }
            } catch {
                log("[input] \(error.localizedDescription)")
                if let id = message.id { reply(ackJSON(id: id, ok: false, error: error.localizedDescription)) }
            }
        }
    }

    let capture = Capture(device: device)
    // The encoder lives on the capture queue. It is rebuilt when the framebuffer changes size,
    // such as when Device Hub resizes the display, and starts with a key frame and a new avcC.
    var encoder: Encoder?
    var encodedSize = (0, 0)
    let trace = ProcessInfo.processInfo.environment["SIMSTREAM_TRACE"] != nil
    var traceInput = 0.0, traceCaptured = 0.0
    if trace { onTouchStart = { capture.queue.async { traceInput = nowMs(); traceCaptured = 0 } } }

    func makeEncoder(width: Int, height: Int) -> Encoder? {
        // H.264 needs even dimensions; VideoToolbox scales the frame to the session's size.
        let w = Int(Double(width) * scale) & ~1, h = Int(Double(height) * scale) & ~1
        do {
            let e = try Encoder(width: w, height: h, fps: fps, bitrateMbps: bitrate)
            e.onPacket = { config, frame, isKey in
                if trace, traceCaptured > 0, frame.count > 8000 {
                    log(String(format: "[trace] captured +%.1f ms, encoded +%.1f ms", traceCaptured - traceInput, nowMs() - traceInput))
                    traceCaptured = 0; traceInput = 0
                }
                if server.broadcast(config: config, currentConfig: e.currentConfig, frame: frame, isKey: isKey) {
                    e.forceKeyFrame = true
                }
            }
            log("[sim] \(width)x\(height) → H.264 \(w)x\(h) @\(fps) fps, \(bitrate) Mbit/s")
            return e
        } catch {
            log("[enc] \(error.localizedDescription)")
            return nil
        }
    }

    capture.onFrame = { pb, changed in
        if trace, changed, traceInput > 0, traceCaptured == 0, nowMs() - traceInput > 1 { traceCaptured = nowMs() }
        let size = (CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb))
        if size != encodedSize {
            encoder?.invalidate()
            encoder = makeEncoder(width: size.0, height: size.1)
            encodedSize = size
        }
        if server.viewerCount > 0 { encoder?.encode(pb) }
    }
    server.onViewerJoined = { capture.queue.async { encoder?.forceKeyFrame = true } }
    try capture.start()
    guard let (w, h) = capture.size else { log("no framebuffer"); exit(1) }

    // A shut-down or rebooted simulator invalidates the framebuffer and the HID service, so the
    // daemon exits and whoever started it starts a new one for the next boot.
    let watch = DispatchSource.makeTimerSource(queue: .main)
    watch.schedule(deadline: .now() + 1, repeating: 1)
    var lastViewer = nowMs()
    watch.setEventHandler {
        let state = device.value(forKey: "stateString") as? String ?? "unknown"
        if state != "Booted" { log("[sim] device is \(state); exiting"); exit(3) }
        if server.viewerCount > 0 { lastViewer = nowMs() }
        if idleExit > 0, nowMs() - lastViewer > idleExit * 1000 {
            log("[sim] no viewer for \(Int(idleExit)) s; exiting")
            exit(0)
        }
    }
    watch.resume()

    // Start dtuhidd now so the first touch doesn't pay for it.
    DispatchQueue.global().async { _ = try? hid() }
    print("{\"port\":\(port),\"token\":\"\(token)\",\"width\":\(Int(Double(w) * scale) & ~1),\"height\":\(Int(Double(h) * scale) & ~1)}")
    fflush(stdout)
    dispatchMain()

default:
    log("unknown command \(command)")
    exit(2)
}
