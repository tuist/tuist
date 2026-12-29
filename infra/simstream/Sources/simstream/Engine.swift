import Foundation
import SimEngine

/// `simstream engine`: one JSON op per stdin line, one JSON answer per stdout line, run in
/// order on one held-open device. For tests and benchmarks; the resident helper links SimEngine.
/// `{"id":1,"op":"tap","x":100,"y":200}` → `{"id":1,"ok":true,"ms":3.1}`.
func runEngine(udid: String, deviceSet: String?) -> Never {
    let device: Device
    do { device = try Device(udid: udid, deviceSet: deviceSet) } catch let e as EngineError {
        emit(["ok": false, "code": e.code, "error": e.message]); exit(e.code == "device_not_booted" ? 0 : 1)
    } catch { emit(["ok": false, "error": "\(error)"]); exit(1) }
    // Opening dtuhidd now keeps the first input from paying for it.
    _ = try? device.hid()
    emit(["ready": true, "udid": udid])

    // stdin is read on its own thread, so a `cancel` op or a closed stdin (the client went
    // away) stops the operation that is running instead of waiting for its deadline.
    let lock = NSLock()
    var queue: [[String: Any]] = [], closed = false
    var running: (id: AnyHashable?, deadline: Deadline)?
    let ready = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        while let line = readLine() {
            guard let data = line.data(using: .utf8),
                  let req = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { emit(["ok": false, "code": "invalid_request", "error": "not a JSON object"]); continue }
            lock.lock()
            if req["op"] as? String == "cancel" {
                let target = req["target"] as? AnyHashable
                if let r = running, target == nil || r.id == target { r.deadline.cancel() }
                queue.removeAll { target == nil || ($0["id"] as? AnyHashable) == target }
                lock.unlock()
                emit(["id": req["id"] ?? NSNull(), "ok": true])
                continue
            }
            queue.append(req)
            lock.unlock()
            ready.signal()
        }
        lock.lock(); closed = true; running?.deadline.cancel(); lock.unlock()
        ready.signal()
    }

    while true {
        ready.wait()
        lock.lock()
        if queue.isEmpty { let done = closed; lock.unlock(); if done { exit(0) }; continue }
        let req = queue.removeFirst()
        let dl = Deadline(ms: (req["deadlineMs"] as? NSNumber)?.doubleValue ?? 5000)
        running = (req["id"] as? AnyHashable, dl)
        if closed { dl.cancel() }
        lock.unlock()
        let start = nowMs()
        var reply: [String: Any] = ["id": req["id"] ?? NSNull()]
        do {
            let result = try device.run { try handle(req, device, dl) }
            reply["ok"] = true
            reply.merge(result) { _, new in new }
        } catch let e as EngineError {
            reply["ok"] = false; reply["code"] = e.code; reply["error"] = e.message
            if let c = e.candidates { reply["candidates"] = c }
        } catch {
            reply["ok"] = false; reply["error"] = "\(error)"
        }
        lock.lock(); running = nil; lock.unlock()
        reply["ms"] = (nowMs() - start).rounded(toPlaces: 2)
        emit(reply)
        if device.state != "Booted" { exit(0) }
    }
}

private func handle(_ r: [String: Any], _ d: Device, _ dl: Deadline) throws -> [String: Any] {
    func num(_ k: String) throws -> Double {
        guard let n = r[k] as? NSNumber else { throw EngineError("invalid_request", "missing \(k)") }
        return n.doubleValue
    }
    switch r["op"] as? String ?? "" {
    case "ping": return d.ping()
    case "screen": return try d.screen().json
    case "tap":
        if r["label"] != nil || r["axId"] != nil {
            let el = try d.tap(Device.Query(label: r["label"] as? String, id: r["axId"] as? String), dl)
            return ["element": el]
        }
        try d.tap(x: try num("x"), y: try num("y"), holdMs: (r["holdMs"] as? NSNumber)?.doubleValue ?? 0, dl)
        return [:]
    case "swipe":
        try d.swipe(from: (try num("x"), try num("y")), to: (try num("endX"), try num("endY")),
                    durationMs: (r["durationMs"] as? NSNumber)?.doubleValue ?? 300, dl)
        return [:]
    case "touch":
        try d.touch(x: try num("x"), y: try num("y"), phase: UInt64(try num("phase")))
        return [:]
    case "key": try d.key(UInt64(try num("usage"))); return [:]
    case "button": try d.button(r["button"] as? String ?? ""); return [:]
    case "type": try d.type(r["text"] as? String ?? ""); return [:]
    case "describe_ui": return ["tree": try d.describeUI(dl, fresh: r["fresh"] as? Bool ?? false)]
    case "find":
        var q = Device.Query(label: r["label"] as? String, id: r["axId"] as? String)
        if let x = r["x"] as? NSNumber, let y = r["y"] as? NSNumber { q.point = (x.doubleValue, y.doubleValue) }
        return ["matches": try d.find(q, dl)]
    case "settle":
        return ["waitedMs": try d.settle(quietMs: (r["quietMs"] as? NSNumber)?.doubleValue ?? 300, dl)]
    case "screenshot":
        let png = try d.screenshot(format: r["format"] as? String ?? "png",
                                   scale: (r["scale"] as? NSNumber)?.doubleValue ?? 1,
                                   quality: (r["quality"] as? NSNumber)?.doubleValue ?? 0.8)
        if let path = r["path"] as? String {
            try png.write(to: URL(fileURLWithPath: path))
            return ["bytes": png.count, "path": path]
        }
        return ["bytes": png.count, "data": png.base64EncodedString()]
    default:
        throw EngineError("invalid_request", "unknown op")
    }
}

private func emit(_ o: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8)
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

private extension Double {
    func rounded(toPlaces p: Int) -> Double { let m = pow(10, Double(p)); return (self * m).rounded() / m }
}
