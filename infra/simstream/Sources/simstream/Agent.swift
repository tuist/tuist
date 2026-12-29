import Foundation
import SimEngine
import SimstreamCore

/// `simstream agent`: the resident helper a simulator's launch agent runs. It holds one
/// SimEngine `Device` open (dtuhidd, framebuffer, accessibility) and runs agents' batches from
/// its control port, so an action costs no process start. It serves no live view and encodes
/// nothing; `serve` does that on the view port.
///
/// A batch runs on the device's serial lane, one op at a time. Each op gets its own `Deadline`,
/// cancelled when the connection that sent it closes or sends `{"cancel":true}`, so a caller
/// that went away never leaves an op waiting or a finger down.
func runAgent(udid: String, deviceSet: String?, port: UInt16, token: String) -> Never {
    let device: Device
    do { device = try Device(udid: udid, deviceSet: deviceSet) } catch {
        log("[agent] \(error)")
        // A device that is not booted has nothing to serve: exit 0, so launchd does not restart
        // the agent every second. Any other failure exits 1 and gets a restart.
        exit((error as? EngineError)?.code == "device_not_booted" ? 0 : 1)
    }
    // Opening dtuhidd now keeps the first input from paying for it.
    _ = try? device.hid()

    let connections = AgentConnections()
    let batches = DispatchQueue(label: "batches", qos: .userInteractive)
    let server: Server
    do {
        server = try Server(port: port, token: token) { data, viewer, reply in
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                reply(batchReplyJSON(id: 0, results: [], error: BatchError(code: "invalid_request", message: "Not a JSON object."),
                                     device: udid, ms: 0))
                return
            }
            // Read here, on the server's queue, so it overtakes the batch it cancels.
            if object["cancel"] as? Bool == true {
                connections.cancel(viewer)
                return
            }
            let connection = connections.get(viewer)
            batches.async { reply(runBatch(object, on: device, connection: connection)) }
        }
    } catch {
        log("[agent] control port \(port): \(error)")
        exit(1)
    }
    server.onViewerJoined = { connections.open($0) }
    server.onViewerLeft = { connections.close($0) }

    // A shut-down or rebooted simulator invalidates the device; exit 0 so launchd leaves it.
    let watch = DispatchSource.makeTimerSource(queue: .main)
    watch.schedule(deadline: .now() + 1, repeating: 1)
    watch.setEventHandler {
        if device.state != "Booted" { log("[agent] device is \(device.state); exiting"); exit(0) }
    }
    watch.resume()
    log("[agent] \(udid) on 127.0.0.1:\(port)")
    // Locals end at their last use in an optimized build: without this the server is freed
    // while its listener still accepts, and no handshake is ever answered.
    withExtendedLifetime((server, watch)) { dispatchMain() }
}

/// One control connection: whether it went away, and the deadline of the op it is running.
final class AgentConnection: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var running: Deadline?

    /// A deadline for the next op, already cancelled when the connection is.
    func deadline(ms: Double) -> Deadline {
        let dl = Deadline(ms: ms)
        lock.lock(); defer { lock.unlock() }
        if cancelled { dl.cancel() } else { running = dl }
        return dl
    }

    /// Cancels the running op, which stops its batch. Without `reopen` (the connection closed)
    /// every later op is cancelled too.
    func cancel(reopen: Bool) {
        lock.lock()
        let dl = running
        cancelled = !reopen
        running = nil
        lock.unlock()
        dl?.cancel()
    }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

final class AgentConnections: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Server.ViewerID: AgentConnection] = [:]

    func open(_ id: Server.ViewerID) { _ = get(id) }

    func get(_ id: Server.ViewerID) -> AgentConnection {
        lock.lock(); defer { lock.unlock() }
        if let c = all[id] { return c }
        let c = AgentConnection()
        all[id] = c
        return c
    }

    func cancel(_ id: Server.ViewerID) { get(id).cancel(reopen: true) }

    func close(_ id: Server.ViewerID) {
        lock.lock()
        let c = all.removeValue(forKey: id)
        lock.unlock()
        c?.cancel(reopen: false)
    }
}

func runBatch(_ object: [String: Any], on device: Device, connection: AgentConnection) -> Data {
    let start = nowMs()
    let batch: Batch
    do { batch = try Batch.parse(object) } catch {
        let e = error as? BatchError ?? BatchError(code: "invalid_request", message: "\(error)")
        return batchReplyJSON(id: (object["id"] as? NSNumber)?.intValue ?? 0, results: [], error: e, device: device.udid, ms: nowMs() - start)
    }
    var results: [[String: Any]] = []
    for (index, op) in batch.ops.enumerated() {
        let opStart = nowMs()
        do {
            var result = try device.run { try run(op, on: device, connection: connection) }
            result["op"] = op.name
            result["ms"] = ((nowMs() - opStart) * 10).rounded() / 10
            results.append(result)
        } catch {
            let failed: BatchError
            switch error {
            case let e as EngineError: failed = BatchError(code: e.code, message: e.message, index: index)
            case let e as BatchError: failed = BatchError(code: e.code, message: e.message, index: index)
            default: failed = BatchError(code: "input_failed", message: "\(error)", index: index)
            }
            return batchReplyJSON(id: batch.id, results: results, error: failed, device: device.udid, ms: nowMs() - start)
        }
    }
    return batchReplyJSON(id: batch.id, results: results, error: nil, device: device.udid, ms: nowMs() - start)
}

private func run(_ op: Op, on d: Device, connection: AgentConnection) throws -> [String: Any] {
    switch op {
    case let .tapPoint(x, y):
        try d.tap(x: x, y: y, holdMs: 0, connection.deadline(ms: 5000))
        return [:]

    case let .tapElement(label, id, waitMs):
        // SimEngine waits until exactly one match is on screen, enabled and still.
        let element = try d.tap(Device.Query(label: label, id: id), connection.deadline(ms: Double(waitMs)))
        return ["element": element]

    case let .swipe(x, y, endX, endY, durationMs):
        try d.swipe(from: (x, y), to: (endX, endY), durationMs: Double(durationMs), connection.deadline(ms: 30000))
        return [:]

    case let .type(text):
        try checkCancelled(connection)
        do { try d.type(text) } catch let e as EngineError where e.code == "invalid_request" {
            // A character no US key types: the server falls back to its script.
            throw BatchError(code: "unsupported", message: e.message)
        }
        return [:]

    case let .key(usage):
        try checkCancelled(connection)
        try d.key(usage)
        return [:]

    case let .button(name):
        try checkCancelled(connection)
        switch name {
        case "home": try d.button("home")
        case "lock", "side-button": try d.button("lock")
        default: throw BatchError(code: "unsupported", message: "The helper has no \(name) button.")
        }
        return [:]

    case .describeUI:
        return ["elements": try d.describeUI(connection.deadline(ms: 10000))]

    case let .settle(quietMs, timeoutMs):
        do {
            _ = try d.settle(quietMs: Double(quietMs), connection.deadline(ms: Double(timeoutMs)))
            return ["settled": true]
        } catch let e as EngineError where e.code == "timeout" {
            // A screen that keeps changing (a spinner, a video) is an answer, not a failure.
            return ["settled": false]
        }
    }
}

private func checkCancelled(_ connection: AgentConnection) throws {
    if connection.isCancelled { throw EngineError("cancelled", "the operation was cancelled") }
}
