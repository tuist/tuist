import Foundation

/// One action of a batch on the control port. Coordinates are points, the units of the
/// accessibility tree's frames, as AXe takes them.
public enum Op: Equatable {
    case tapPoint(x: Double, y: Double)
    /// Waits up to `waitMs` for the element with this accessibility label or identifier.
    case tapElement(label: String?, id: String?, waitMs: Int)
    case swipe(x: Double, y: Double, endX: Double, endY: Double, durationMs: Int)
    case type(String)
    /// A HID keyboard usage (page 0x07), pressed and released.
    case key(UInt64)
    case button(String)
    case describeUI
    /// Waits until the screen has not changed for `quietMs`, at most `timeoutMs`.
    case settle(quietMs: Int, timeoutMs: Int)

    public var name: String {
        switch self {
        case .tapPoint, .tapElement: return "tap"
        case .swipe: return "swipe"
        case .type: return "type"
        case .key: return "key"
        case .button: return "button"
        case .describeUI: return "describe_ui"
        case .settle: return "settle"
        }
    }
}

public let buttons = ["home", "lock", "side-button", "siri", "apple-pay"]

/// `{"id":7,"ops":[{"op":"tap","x":120,"y":300},{"op":"describe_ui"}]}`. The ops run in order
/// and the batch stops at the first one that fails.
public struct Batch: Equatable {
    public let id: Int
    public let ops: [Op]

    public init(id: Int, ops: [Op]) {
        self.id = id
        self.ops = ops
    }
}

public struct BatchError: Error, Equatable {
    public let code: String
    public let message: String
    /// The index of the op that failed, nil when the message itself is invalid.
    public let index: Int?

    public init(code: String, message: String, index: Int? = nil) {
        self.code = code
        self.message = message
        self.index = index
    }
}

/// At most this many ops in one batch, so one message cannot hold the device for long.
public let maxBatchOps = 50

extension Batch {
    public static func parse(_ object: [String: Any]) throws -> Batch {
        guard let id = (object["id"] as? NSNumber)?.intValue else {
            throw BatchError(code: "invalid_request", message: "A batch needs a numeric `id`.")
        }
        guard let raw = object["ops"] as? [[String: Any]], !raw.isEmpty else {
            throw BatchError(code: "invalid_request", message: "A batch needs a non-empty `ops` list.")
        }
        guard raw.count <= maxBatchOps else {
            throw BatchError(code: "invalid_request", message: "A batch holds at most \(maxBatchOps) ops.")
        }
        return Batch(id: id, ops: try raw.enumerated().map { try parseOp($1, index: $0) })
    }

    static func parseOp(_ o: [String: Any], index: Int) throws -> Op {
        func fail(_ message: String) -> BatchError { BatchError(code: "invalid_op", message: message, index: index) }
        func number(_ k: String) -> Double? {
            guard let n = o[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        func point(_ k: String) throws -> Double {
            guard let v = number(k), v >= 0 else { throw fail("`\(k)` must be a number of points, 0 or more.") }
            return v
        }
        func milliseconds(_ k: String, _ fallback: Int, max: Int) -> Int {
            min(Swift.max(Int(number(k) ?? Double(fallback)), 0), max)
        }
        func text(_ k: String) -> String? { (o[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }

        switch o["op"] as? String {
        case "tap":
            if text("label") != nil || text("id") != nil {
                return .tapElement(label: text("label"), id: text("id"), waitMs: milliseconds("wait_ms", 5000, max: 30000))
            }
            return .tapPoint(x: try point("x"), y: try point("y"))
        case "swipe":
            return .swipe(x: try point("x"), y: try point("y"), endX: try point("end_x"), endY: try point("end_y"),
                          durationMs: milliseconds("duration_ms", 300, max: 5000))
        case "type":
            guard let s = text("text") else { throw fail("`type` needs `text`.") }
            return .type(s)
        case "key":
            guard let k = number("key"), let usage = UInt64(exactly: k), usage <= 0xFF else {
                throw fail("`key` needs `key`, a HID usage code from 0 to 255.")
            }
            return .key(usage)
        case "button":
            guard let b = o["button"] as? String, buttons.contains(b) else {
                throw fail("`button` needs `button`: one of \(buttons.joined(separator: ", ")).")
            }
            return .button(b)
        case "describe_ui":
            return .describeUI
        case "settle":
            return .settle(quietMs: milliseconds("quiet_ms", 300, max: 5000), timeoutMs: milliseconds("timeout_ms", 3000, max: 30000))
        case let other:
            throw fail("Unknown op \(other.map { "\"\($0)\"" } ?? "(none)").")
        }
    }
}

/// The reply to a batch: one result per op that ran, and on failure the index and error of
/// the op that stopped it.
public func batchReplyJSON(id: Int, results: [[String: Any]], error: BatchError?, device: String, ms: Double) -> Data {
    var o: [String: Any] = ["id": id, "ok": error == nil, "results": results, "device": device,
                            "ms": (ms * 10).rounded() / 10]
    if let error {
        var e: [String: Any] = ["code": error.code, "message": error.message]
        if let index = error.index { e["index"] = index }
        o["error"] = e
    }
    return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8)
}
