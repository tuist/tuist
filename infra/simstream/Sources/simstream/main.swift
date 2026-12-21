// simstream: live view of one booted simulator. Captures the framebuffer through SimulatorKit,
// encodes it with hardware H.264 and serves it over a WebSocket on 127.0.0.1, which also takes
// touch, key, button, text and paste input and sends it through dtuhidd, the HID path AXe uses,
// turns and shakes the device, and streams an app's log to the viewer that asks.
// See README.md for options and the protocol.
import CoreVideo
import Foundation
import SimEngine
import SimstreamCore

var opts: [String: String] = [:]
var positional: [String] = []
do {
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let a = it.next() {
        if a.hasPrefix("--") { opts[String(a.dropFirst(2))] = it.next() ?? "" } else { positional.append(a) }
    }
}
// Lets the create script tell a simstream that has `agent` from an older one. With `--all` it
// lists every capability on one line; an older build ignores the flag and prints `agent`.
if positional.first == "capabilities" {
    print(opts["all"] != nil ? "agent display" : "agent")
    exit(0)
}
// The Mac's own screen; needs no simulator.
if positional.first == "display" { runDisplay(opts: opts) }
guard let command = positional.first, let udid = opts["udid"] else {
    log("usage: simstream serve|agent|engine|tap --udid <udid> [options]")
    exit(2)
}
let deviceSet = opts["device-set"]
guard let device = Sim.device(udid: udid, deviceSet: deviceSet) else {
    log("device \(udid) not found")
    // The helper's launch agent restarts it only after a failure; a deleted device is not one.
    exit(command == "agent" ? 0 : 1)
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

/// `xcrun simctl` on this device's set. Without a UTF-8 locale simctl reads and writes text
/// as Mac Roman: "café" arrived as "cafÃ©".
func simctl(_ args: [String]) -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    p.arguments = ["simctl"] + (deviceSet.map { ["--set", $0] } ?? []) + args
    p.environment = ProcessInfo.processInfo.environment.merging(["LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]) { _, new in new }
    return p
}

/// Runs simctl to the end and returns its stdout.
@discardableResult
func runSimctl(_ args: [String], stdin: String? = nil) throws -> String {
    let p = simctl(args)
    let out = Pipe(), inp = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    if stdin != nil { p.standardInput = inp }
    try p.run()
    if let stdin {
        inp.fileHandleForWriting.write(Data(stdin.utf8))
        try inp.fileHandleForWriting.close()
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw err("simctl \(args.first ?? "") exited \(p.terminationStatus)") }
    return String(decoding: data, as: UTF8.self)
}

/// Puts `text` on the simulator's pasteboard.
func setPasteboard(_ text: String) throws { try runSimctl(["pbcopy", udid], stdin: text) }

/// Text to every viewer, and to one; set once the server runs.
var broadcastText: (Data) -> Void = { _ in }
var sendText: (Server.ViewerID, Data) -> Void = { _, _ in }

func json(_ o: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) }

/// One `log stream` per viewer that asked for an app's log.
let logLock = NSLock()
var logStreams: [Server.ViewerID: Process] = [:]

func stopLogs(_ viewer: Server.ViewerID) {
    logLock.lock()
    let p = logStreams.removeValue(forKey: viewer)
    logLock.unlock()
    if let p, p.isRunning { p.terminate() }
}

/// Streams the log of the app with `bundleID` to `viewer` as {"log":"<lines>"} messages, with
/// the filter `tuist simulator logs` uses: the app's own process, by the executable its
/// installed Info.plist names. A simulator logs about 70 MB a second unfiltered.
func startLogs(_ bundleID: String, viewer: Server.ViewerID) throws {
    stopLogs(viewer)
    let container = try? runSimctl(["get_app_container", udid, bundleID, "app"]).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let container, !container.isEmpty else { throw err("\(bundleID) is not installed") }
    guard let info = NSDictionary(contentsOfFile: container + "/Info.plist"),
          let exe = info["CFBundleExecutable"] as? String, !exe.isEmpty,
          !exe.contains("\""), !exe.contains("\\")
    else { throw err("the app's executable name cannot be matched") }
    let p = simctl(["spawn", udid, "log", "stream", "--style", "compact", "--predicate", "process == \"\(exe)\""])
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    var pending = Data()
    out.fileHandleForReading.readabilityHandler = { h in
        let chunk = h.availableData
        if chunk.isEmpty { h.readabilityHandler = nil; return }
        pending.append(chunk)
        // Whole lines only, so a line split across reads arrives in one piece.
        guard let cut = pending.lastIndex(of: UInt8(ascii: "\n")) else { return }
        let lines = String(decoding: pending[...cut], as: UTF8.self)
        pending.removeSubrange(...cut)
        sendText(viewer, json(["log": lines]))
    }
    p.terminationHandler = { p in
        logLock.lock()
        let current = logStreams[viewer] === p
        if current { logStreams[viewer] = nil }
        logLock.unlock()
        // A stream nobody stopped ended on its own, for example because the simulator shut down.
        if current { sendText(viewer, json(["logs": "ended"])) }
    }
    // Registered before it runs, so a stream that ends at once still reports it.
    logLock.lock(); logStreams[viewer] = p; logLock.unlock()
    do { try p.run() } catch { stopLogs(viewer); throw error }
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

/// Sends one input from `viewer`. Throws for input that can't be sent, such as text with a
/// character no key types; nothing of that input is sent then.
func send(_ input: Input, from viewer: Server.ViewerID) throws {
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
    case .shake:
        // What dtmotiond's own shake action posts; UIKit turns it into a motion event.
        try runSimctl(["spawn", udid, "notifyutil", "-p", "com.apple.UIKit.SimulatorShake"])
    case .appSwitcher:
        let h = try hid()
        let home = Button.home.usage
        for _ in 0..<2 {
            h.button(page: home.page, usage: home.code, down: true)
            h.button(page: home.page, usage: home.code, down: false)
            // Two presses sent back to back reach SpringBoard as one.
            usleep(150_000)
        }
    case let .rotate(direction):
        let orientation = try Orientation.rotate(device, direction)
        broadcastText(json(["orientation": orientation]))
    case let .logs(app):
        if let app { try startLogs(app, viewer: viewer) } else { stopLogs(viewer) }
    }
}

switch command {
case "engine":
    runEngine(udid: udid, deviceSet: deviceSet)

case "agent":
    guard let port = opts["control-port"].flatMap(UInt16.init),
          let token = ProcessInfo.processInfo.environment["SIMSTREAM_TOKEN"], !token.isEmpty
    else { log("usage: SIMSTREAM_TOKEN=<token> simstream agent --udid <udid> --control-port <port>"); exit(2) }
    runAgent(udid: udid, deviceSet: deviceSet, port: port, token: token)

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
    // Each viewer's touches are applied spaced as it sent them (`InputPacer`). Only the server's queue, where input
    // arrives and viewers leave, touches this.
    var inputPacers: [Server.ViewerID: InputPacer] = [:]
    let server = try Server(port: port, token: token) { data, viewer, reply in
        let received = nowMs()
        let message: InputMessage
        do { message = try InputMessage.parse(data) } catch {
            log("[input] rejected: \(error)")
            return
        }
        var due: Double?
        if case .touch = message.input, let sentAt = message.sentAt {
            due = inputPacers[viewer, default: InputPacer()].due(sentAt: sentAt, receivedAt: received)
        }
        inputQueue.async {
            // Waiting here holds back the inputs behind it too, which keeps them in order.
            if let due { wait(untilMs: due) }
            do {
                try send(message.input, from: viewer)
                guard let id = message.id else { return }
                switch message.input {
                case .shake, .rotate, .logs:
                    // Done once send returned; dtuhidd has nothing to confirm.
                    reply(ackJSON(id: id, ok: true))
                    return
                default: break
                }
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
            e.onPacket = { config, frame, isKey, time in
                if trace, traceCaptured > 0, frame.count > 8000 {
                    log(String(format: "[trace] captured +%.1f ms, encoded +%.1f ms", traceCaptured - traceInput, nowMs() - traceInput))
                    traceCaptured = 0; traceInput = 0
                }
                if server.broadcast(config: config, currentConfig: e.currentConfig, frame: frame, isKey: isKey, time: time) {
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
    server.onViewerJoined = { viewer in
        capture.queue.async { encoder?.forceKeyFrame = true }
        // On the input queue, so it can't overtake a rotation this viewer asks for next.
        inputQueue.async {
            guard let orientation = try? Orientation.current(device) else { return }
            sendText(viewer, json(["orientation": orientation]))
        }
    }
    server.onViewerLeft = { viewer in
        inputPacers[viewer] = nil
        stopLogs(viewer)
    }
    broadcastText = { server.broadcastText($0) }
    sendText = { server.send(to: $0, $1) }
    try capture.start()
    guard let (w, h) = capture.size else { log("no framebuffer"); exit(1) }

    // A shut-down or rebooted simulator invalidates the framebuffer and the HID service, so the
    // daemon exits and whoever started it starts a new one for the next boot.
    let watch = DispatchSource.makeTimerSource(queue: .main)
    watch.schedule(deadline: .now() + 1, repeating: 1)
    var lastViewer = nowMs()
    watch.setEventHandler {
        let state = device.value(forKey: "stateString") as? String ?? "unknown"
        if state != "Booted" { log("[sim] device is \(state); exiting"); exit(0) }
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
