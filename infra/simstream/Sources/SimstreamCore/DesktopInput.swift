import Foundation

/// One input message from a viewer of a Mac's whole screen (`simstream display`), as JSON
/// text on the WebSocket. Points are 0...1 from the display's top left.
public enum DesktopInput: Equatable {
    /// `button` uses the DOM's numbering: 0 left, 1 middle, 2 right. A move without a
    /// pressed button only moves the pointer.
    case mouse(x: Double, y: Double, button: MouseButton, phase: TouchPhase)
    /// Pixels, positive `dy` scrolling content up as a trackpad swipe up does.
    case scroll(x: Double, y: Double, dx: Double, dy: Double)
    /// A HID keyboard usage (page 0x07), as the simulator view sends it.
    case key(usage: UInt64, down: Bool)
    /// Typed as Unicode keyboard events, so any character works.
    case text(String)
    /// Put on the Mac's pasteboard and pasted with Cmd+V.
    case paste(String)
}

public enum MouseButton: UInt64 { case left = 0, middle = 1, right = 2 }

public struct DesktopInputMessage: Equatable {
    public let input: DesktopInput
    /// When set, the viewer wants `{"ack":id,"ok":...}` once the input was posted.
    public let id: Int?

    public init(input: DesktopInput, id: Int?) {
        self.input = input
        self.id = id
    }

    /// Parses `{"t":"mouse","x":0.5,"y":0.6,"p":0,"b":0}` and the other kinds in README.md.
    /// Points outside the display are clamped to its edge.
    public static func parse(_ data: Data) throws -> DesktopInputMessage {
        guard let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw InputError.notJSON }
        guard let t = msg["t"] as? String else { throw InputError.missing("t") }
        let id = (msg["id"] as? NSNumber)?.intValue
        func number(_ k: String) -> Double? {
            guard let n = msg[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        func unit(_ k: String) throws -> Double {
            guard let v = number(k) else { throw InputError.missing(k) }
            return min(max(v, 0), 1)
        }
        func string(_ k: String) throws -> String {
            guard let s = msg[k] as? String else { throw InputError.missing(k) }
            return s
        }
        let input: DesktopInput
        switch t {
        case "mouse":
            guard let phase = TouchPhase(rawValue: UInt64(exactly: number("p") ?? 1) ?? 99) else { throw InputError.invalid("p") }
            guard let button = MouseButton(rawValue: UInt64(exactly: number("b") ?? 0) ?? 99) else { throw InputError.invalid("b") }
            input = .mouse(x: try unit("x"), y: try unit("y"), button: button, phase: phase)
        case "scroll":
            // One wheel event moves at most this far; a browser's deltas past it are a mistake.
            let limit = 10000.0
            let dx = min(max(number("dx") ?? 0, -limit), limit), dy = min(max(number("dy") ?? 0, -limit), limit)
            input = .scroll(x: try unit("x"), y: try unit("y"), dx: dx, dy: dy)
        case "key":
            guard let u = number("u"), let usage = UInt64(exactly: u), DesktopKeys.keyCode(usage: usage) != nil else {
                throw InputError.invalid("u")
            }
            input = .key(usage: usage, down: msg["d"] as? Bool ?? true)
        case "text":
            input = .text(try string("s"))
        case "paste":
            input = .paste(try string("s"))
        default:
            throw InputError.unknownType(t)
        }
        return DesktopInputMessage(input: input, id: id)
    }
}

/// HID keyboard usages (page 0x07) to macOS virtual key codes (`kVK_*` in HIToolbox's
/// Events.h), for the keys the dashboard sends.
public enum DesktopKeys {
    private static let codes: [UInt64: UInt16] = {
        var m: [UInt64: UInt16] = [:]
        // A to Z.
        let letters: [UInt16] = [0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E,
                                 0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06]
        for (i, c) in letters.enumerated() { m[0x04 + UInt64(i)] = c }
        // 1 to 9, then 0.
        let digits: [UInt16] = [0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19, 0x1D]
        for (i, c) in digits.enumerated() { m[0x1E + UInt64(i)] = c }
        // F1 to F12.
        let functions: [UInt16] = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F]
        for (i, c) in functions.enumerated() { m[0x3A + UInt64(i)] = c }
        let rest: [UInt64: UInt16] = [
            0x28: 0x24, 0x29: 0x35, 0x2A: 0x33, 0x2B: 0x30, 0x2C: 0x31, 0x2D: 0x1B, 0x2E: 0x18, 0x2F: 0x21,
            0x30: 0x1E, 0x31: 0x2A, 0x33: 0x29, 0x34: 0x27, 0x35: 0x32, 0x36: 0x2B, 0x37: 0x2F, 0x38: 0x2C,
            0x39: 0x39, 0x4A: 0x73, 0x4B: 0x74, 0x4C: 0x75, 0x4D: 0x77, 0x4E: 0x79, 0x4F: 0x7C, 0x50: 0x7B,
            0x51: 0x7D, 0x52: 0x7E, 0x58: 0x4C, 0x64: 0x0A,
            0xE0: 0x3B, 0xE1: 0x38, 0xE2: 0x3A, 0xE3: 0x37, 0xE4: 0x3E, 0xE5: 0x3C, 0xE6: 0x3D, 0xE7: 0x36,
        ]
        m.merge(rest) { _, new in new }
        return m
    }()

    public static func keyCode(usage: UInt64) -> UInt16? { codes[usage] }

    /// The modifier a usage holds, as a bit of `Modifiers`, or nil for other keys.
    public static func modifier(usage: UInt64) -> Modifiers? {
        switch usage {
        case 0xE0, 0xE4: return .control
        case 0xE1, 0xE5: return .shift
        case 0xE2, 0xE6: return .option
        case 0xE3, 0xE7: return .command
        default: return nil
        }
    }

    public struct Modifiers: OptionSet, Equatable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1)
        public static let shift = Modifiers(rawValue: 2)
        public static let option = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)
    }
}

/// Counts clicks the way macOS does for a double or triple click: a press near the last
/// one, within the system's double-click interval, continues its count.
public struct ClickCounter {
    private var last: (x: Double, y: Double, time: Double, button: MouseButton)?
    private var count = 0
    private let interval: Double
    private let radius: Double

    /// `interval` in milliseconds, `radius` in points.
    public init(interval: Double = 500, radius: Double = 4) {
        self.interval = interval
        self.radius = radius
    }

    /// The click count of a press at (`x`, `y`) points at `time` milliseconds.
    public mutating func press(x: Double, y: Double, time: Double, button: MouseButton) -> Int {
        if let l = last, l.button == button, time - l.time <= interval, abs(x - l.x) <= radius, abs(y - l.y) <= radius {
            count += 1
        } else {
            count = 1
        }
        last = (x, y, time, button)
        return count
    }
}
