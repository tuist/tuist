import Foundation

/// One input message from a viewer, as JSON text on the WebSocket.
public enum Input: Equatable {
    /// Points are 0...1 from the panel's top left; a second point makes a two-finger touch.
    case touch(x: Double, y: Double, second: (x: Double, y: Double)?, phase: TouchPhase)
    /// A HID keyboard usage (page 0x07).
    case key(usage: UInt64, down: Bool)
    case button(Button, down: Bool)
    /// Typed as key presses; only characters `KeyMap` knows.
    case text(String)
    /// Put on the simulator's pasteboard and pasted with Cmd+V.
    case paste(String)
    /// What Simulator's Device > Shake does.
    case shake
    /// Home pressed twice.
    case appSwitcher
    case rotate(Rotation)
    /// Streams the log of the app with this bundle ID to this viewer; nil stops it.
    case logs(app: String?)

    public static func == (a: Input, b: Input) -> Bool {
        switch (a, b) {
        case let (.touch(ax, ay, a2, ap), .touch(bx, by, b2, bp)):
            return ax == bx && ay == by && ap == bp && a2?.x == b2?.x && a2?.y == b2?.y
        case let (.key(au, ad), .key(bu, bd)): return au == bu && ad == bd
        case let (.button(ab, ad), .button(bb, bd)): return ab == bb && ad == bd
        case let (.text(a), .text(b)), let (.paste(a), .paste(b)): return a == b
        case (.shake, .shake), (.appSwitcher, .appSwitcher): return true
        case let (.rotate(a), .rotate(b)): return a == b
        case let (.logs(a), .logs(b)): return a == b
        default: return false
        }
    }
}

/// Which way the device turns, as Simulator's Rotate Left and Rotate Right do.
public enum Rotation: String {
    case left, right

    private static let counterclockwise = ["portrait", "landscapeLeft", "portraitUpsideDown", "landscapeRight"]

    /// The orientation a turn from `orientation` ends in. A just-booted simulator reports "unknown", which counts
    /// as portrait.
    public func orientation(after orientation: String) -> String {
        let all = Self.counterclockwise
        let index = all.firstIndex(of: orientation) ?? 0
        return all[(index + (self == .left ? 1 : all.count - 1)) % all.count]
    }
}

public enum TouchPhase: UInt64 { case start = 0, move = 1, end = 2 }

public enum Button: String {
    case home, lock

    /// Consumer page (0x0C) usages: Menu for Home, Power for the side button.
    public var usage: (page: UInt64, code: UInt64) {
        switch self {
        case .home: return (0x0C, 0x40)
        case .lock: return (0x0C, 0x30)
        }
    }
}

public struct InputMessage: Equatable {
    public let input: Input
    /// When set, the viewer wants `{"ack":id,"ok":...}` once the input was taken.
    public let id: Int?
    /// When the viewer sent a touch, in milliseconds on its own clock (`ts`), so `InputPacer` can apply touches
    /// spaced as they were sent.
    public let sentAt: Double?

    public init(input: Input, id: Int?, sentAt: Double? = nil) {
        self.input = input
        self.id = id
        self.sentAt = sentAt
    }
}

/// Applies a viewer's touches spaced as the viewer sent them, however unevenly the network delivers them; the input
/// side of the viewers' frame pacers. A drag's list follows the finger, so moves that a stalled connection hands
/// over together would make it stand still and then jump.
///
/// A touch's transit is when it arrived here minus when it was sent, which also holds the offset between the two
/// clocks. A touch is due at its send time plus the shortest transit of the last two seconds plus the spread of the
/// transits above it (their 95th percentile), capped at `maxDelay`, past which a late touch is applied late instead of
/// every touch waiting. The delay shrinks by half a millisecond a touch when the network calms down and grows at once
/// when it gets worse. Touches are never applied before they arrive or out of order.
public struct InputPacer {
    public static var window: Double { 2000 }
    public static var maxDelay: Double { 50 }

    private var transits: [(arrived: Double, transit: Double)] = []
    private var offset: Double?
    private var lastDue = -Double.infinity

    public init() {}

    /// When to apply a touch sent at `sentAt` on the viewer's clock that arrived at `receivedAt` on this Mac's, both
    /// in milliseconds; the result is on this Mac's clock.
    public mutating func due(sentAt: Double, receivedAt: Double) -> Double {
        transits.append((receivedAt, receivedAt - sentAt))
        if let stale = transits.firstIndex(where: { $0.arrived >= receivedAt - Self.window }), stale > 0 {
            transits.removeFirst(stale)
        }
        let base = transits.map(\.transit).min() ?? 0
        let spreads = transits.map { $0.transit - base }.sorted()
        let target = base + min(spreads[Int(Double(spreads.count - 1) * 0.95)], Self.maxDelay)
        let shrunk = offset.map { target < $0 ? max(target, $0 - 0.5) : target } ?? target
        let current = min(shrunk, base + Self.maxDelay)
        offset = current
        let due = max(sentAt + current, receivedAt, lastDue)
        lastDue = due
        return due
    }
}

public enum InputError: Error, Equatable {
    case notJSON, unknownType(String), missing(String), invalid(String)
}

extension InputMessage {
    /// Parses `{"t":"touch","x":0.5,"y":0.6,"p":0}` and the other message kinds in README.md.
    /// Points outside the screen are clamped to its edge, as a finger dragged off it would be.
    public static func parse(_ data: Data) throws -> InputMessage {
        guard let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw InputError.notJSON }
        guard let t = msg["t"] as? String else { throw InputError.missing("t") }
        let id = (msg["id"] as? NSNumber)?.intValue
        func number(_ k: String) -> Double? {
            guard let n = msg[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            return n.doubleValue
        }
        func unit(_ k: String) throws -> Double {
            guard let v = number(k), v.isFinite else { throw InputError.missing(k) }
            return min(max(v, 0), 1)
        }
        func string(_ k: String) throws -> String {
            guard let s = msg[k] as? String else { throw InputError.missing(k) }
            return s
        }
        let down = msg["d"] as? Bool ?? true
        let input: Input
        switch t {
        case "touch":
            let p = number("p") ?? 0
            guard let phase = TouchPhase(rawValue: UInt64(exactly: p) ?? 99) else { throw InputError.invalid("p") }
            let second = msg["x2"] != nil || msg["y2"] != nil ? (x: try unit("x2"), y: try unit("y2")) : nil
            input = .touch(x: try unit("x"), y: try unit("y"), second: second, phase: phase)
        case "key":
            guard let u = number("u"), let usage = UInt64(exactly: u), usage > 0, usage <= 0xFF else { throw InputError.invalid("u") }
            input = .key(usage: usage, down: down)
        case "button":
            guard let b = Button(rawValue: try string("b")) else { throw InputError.invalid("b") }
            input = .button(b, down: down)
        case "text":
            input = .text(try string("s"))
        case "paste":
            input = .paste(try string("s"))
        case "shake":
            input = .shake
        case "appswitcher":
            input = .appSwitcher
        case "rotate":
            guard let r = Rotation(rawValue: try string("dir")) else { throw InputError.invalid("dir") }
            input = .rotate(r)
        case "logs":
            // The ID ends up in a shell-free argument list, but a bundle ID has only these
            // characters, and anything else is a mistake worth reporting.
            if msg["app"] == nil || msg["app"] is NSNull {
                input = .logs(app: nil)
            } else {
                let app = try string("app")
                guard !app.isEmpty, app.count <= 255,
                      app.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "." || $0 == "-" })
                else { throw InputError.invalid("app") }
                input = .logs(app: app)
            }
        default:
            throw InputError.unknownType(t)
        }
        let sentAt = number("ts").flatMap { $0.isFinite ? $0 : nil }
        return InputMessage(input: input, id: id, sentAt: sentAt)
    }
}

/// The reply to a message with an id.
public func ackJSON(id: Int, ok: Bool, error: String? = nil) -> Data {
    var o: [String: Any] = ["ack": id, "ok": ok]
    if let error { o["error"] = error }
    return try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
}
