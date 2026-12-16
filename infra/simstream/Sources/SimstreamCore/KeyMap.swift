/// Characters a US hardware keyboard can type, as HID keyboard usages (page 0x07).
public enum KeyMap {
    public static let leftShift: UInt64 = 0xE1
    public static let leftCommand: UInt64 = 0xE3
    public static let v: UInt64 = 0x19

    public struct Stroke: Equatable {
        public let usage: UInt64
        public let shift: Bool
    }

    private static let unshifted: [Character: UInt64] = {
        var m: [Character: UInt64] = [
            "\n": 0x28, "\t": 0x2B, " ": 0x2C, "-": 0x2D, "=": 0x2E, "[": 0x2F, "]": 0x30, "\\": 0x31,
            ";": 0x33, "'": 0x34, "`": 0x35, ",": 0x36, ".": 0x37, "/": 0x38, "0": 0x27,
        ]
        for (i, c) in "abcdefghijklmnopqrstuvwxyz".enumerated() { m[c] = 0x04 + UInt64(i) }
        for (i, c) in "123456789".enumerated() { m[c] = 0x1E + UInt64(i) }
        return m
    }()

    private static let shifted: [Character: UInt64] = {
        var m: [Character: UInt64] = [
            "_": 0x2D, "+": 0x2E, "{": 0x2F, "}": 0x30, "|": 0x31, ":": 0x33, "\"": 0x34, "~": 0x35,
            "<": 0x36, ">": 0x37, "?": 0x38, ")": 0x27,
        ]
        for (i, c) in "ABCDEFGHIJKLMNOPQRSTUVWXYZ".enumerated() { m[c] = 0x04 + UInt64(i) }
        for (i, c) in "!@#$%^&*(".enumerated() { m[c] = 0x1E + UInt64(i) }
        return m
    }()

    public static func stroke(for c: Character) -> Stroke? {
        if let u = unshifted[c] { return Stroke(usage: u, shift: false) }
        if let u = shifted[c] { return Stroke(usage: u, shift: true) }
        return nil
    }

    /// The strokes for `text`, or the first character no key types, such as "é" or an emoji,
    /// which go through the pasteboard instead.
    public static func strokes(for text: String) -> Result<[Stroke], UnmappableCharacter> {
        var out: [Stroke] = []
        for c in text {
            guard let s = stroke(for: c == "\r\n" || c == "\r" ? "\n" : c) else { return .failure(UnmappableCharacter(character: c)) }
            out.append(s)
        }
        return .success(out)
    }

    public struct UnmappableCharacter: Error, Equatable {
        public let character: Character
    }
}
