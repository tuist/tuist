// simstream: live view of one booted simulator. Captures the framebuffer through SimulatorKit,
// encodes it with hardware H.264 and serves it over a WebSocket on 127.0.0.1, which also takes
// touch, key and button input and sends it through dtuhidd, the same HID path AXe uses.
//
//   simstream serve --udid <udid> [--device-set <path>] [--port 3300] [--token <t>]
//                   [--scale 1.0] [--bitrate 5] [--fps 60]
//   simstream tap --udid <udid> [--device-set <path>] <x> <y>
import CoreVideo
import Foundation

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
guard let device = Sim.device(udid: udid, deviceSet: opts["device-set"]) else {
    log("device \(udid) not found")
    exit(1)
}

let hidLock = NSLock()
var hidConnection: DTUHID?
func hid() throws -> DTUHID {
    hidLock.lock(); defer { hidLock.unlock() }
    if let hidConnection { return hidConnection }
    let h = try DTUHID.connect(device: device)
    hidConnection = h
    return h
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
    let token = opts["token"] ?? UUID().uuidString
    let scale = Double(opts["scale"] ?? "1") ?? 1
    let fps = Int(opts["fps"] ?? "60") ?? 60
    let bitrate = Double(opts["bitrate"] ?? "5") ?? 5

    let capture = Capture(device: device)
    try capture.start()
    guard let (w, h) = capture.size else { log("no framebuffer"); exit(1) }
    // H.264 needs even dimensions.
    let ew = Int(Double(w) * scale) & ~1, eh = Int(Double(h) * scale) & ~1
    let encoder = try Encoder(width: ew, height: eh, fps: fps, bitrateMbps: bitrate)
    log("[sim] \(w)x\(h) → H.264 \(ew)x\(eh) @\(fps) fps, \(bitrate) Mbit/s")

    let server = try Server(port: port, token: token) { data, reply in
        guard let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let t = msg["t"] as? String else { return }
        let id = msg["id"] as? Int
        func d(_ k: String) -> Double? { (msg[k] as? NSNumber)?.doubleValue }
        do {
            let h = try hid()
            switch t {
            case "touch":
                guard let x = d("x"), let y = d("y") else { return }
                if d("p") ?? 0 == 0 { NotificationCenter.default.post(name: .init("touchStart"), object: nil) }
                h.touch(x, y, x2: d("x2"), y2: d("y2"), phase: UInt64(d("p") ?? 0))
            case "key":
                h.key(UInt64(d("u") ?? 0), down: msg["d"] as? Bool ?? true)
            case "button":
                let usage: UInt64 = (msg["b"] as? String) == "lock" ? 0x30 : 0x40
                h.button(page: 0x0C, usage: usage, down: msg["d"] as? Bool ?? true)
            default: return
            }
            if let id {
                h.barrier { ok in
                    if !ok { hidLock.lock(); hidConnection = nil; hidLock.unlock() }
                    reply(Data("{\"ack\":\(id),\"ok\":\(ok)}".utf8))
                }
            }
        } catch {
            if let id { reply(Data("{\"ack\":\(id),\"ok\":false,\"error\":\"\(error.localizedDescription)\"}".utf8)) }
        }
    }
    server.onViewerJoined = { encoder.forceKeyFrame = true }

    // SIMSTREAM_TRACE=1 logs, for each touch start, how long until the framebuffer changed
    // and until that frame came out of the encoder.
    let trace = ProcessInfo.processInfo.environment["SIMSTREAM_TRACE"] != nil
    var traceInput = 0.0, traceCaptured = 0.0
    if trace {
        NotificationCenter.default.addObserver(forName: .init("touchStart"), object: nil, queue: nil) { _ in
            capture.queue.async { traceInput = nowMs(); traceCaptured = 0 }
        }
    }
    encoder.onPacket = { config, frame, isKey in
        if trace, traceCaptured > 0, frame.count > 8000 {
            log(String(format: "[trace] captured +%.1f ms, encoded +%.1f ms", traceCaptured - traceInput, nowMs() - traceInput))
            traceCaptured = 0; traceInput = 0
        }
        if server.broadcast(config: config, currentConfig: encoder.currentConfig, frame: frame, isKey: isKey) {
            encoder.forceKeyFrame = true
        }
    }
    capture.onFrame = { pb, changed in
        if trace, changed, traceInput > 0, traceCaptured == 0, nowMs() - traceInput > 1 { traceCaptured = nowMs() }
        if server.viewerCount > 0 { encoder.encode(pb) }
    }
    // Start dtuhidd now so the first touch doesn't pay for it.
    DispatchQueue.global().async { _ = try? hid() }
    print("{\"port\":\(port),\"token\":\"\(token)\",\"width\":\(ew),\"height\":\(eh)}")
    fflush(stdout)
    dispatchMain()

default:
    log("unknown command \(command)")
    exit(2)
}
