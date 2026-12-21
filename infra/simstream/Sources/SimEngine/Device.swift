import CoreGraphics
import Foundation
import ImageIO
import IOSurface
import SimstreamCore
import UniformTypeIdentifiers

/// A failure with a stable code; the codes match `Tuist.Sandboxes.Devices`' where one exists.
public struct EngineError: Error, CustomStringConvertible {
    public let code: String
    public let message: String
    public var candidates: [[String: Any]]?
    public init(_ code: String, _ message: String, candidates: [[String: Any]]? = nil) {
        self.code = code; self.message = message; self.candidates = candidates
    }
    public var description: String { "\(code): \(message)" }
}

/// One booted simulator, held open for the life of the process: the dtuhidd connection for
/// input, the framebuffer port for screenshots and settling, and the accessibility bridge.
/// Coordinates are UIKit points of the portrait screen, as AXe's and `describeUI`'s are.
/// Callers run one operation at a time (`run` serializes them).
public final class Device {
    public let udid: String
    let sim: NSObject
    private let capture: Capture
    private let ax: Accessibility
    private let hidLock = NSLock()
    private var hidConnection: DTUHID?
    private let lane = DispatchQueue(label: "device", qos: .userInteractive)
    /// The last accessibility snapshot, reused while the screen shows the same frame and no
    /// input has been sent since. Reading the tree costs one round trip per element (about
    /// 0.5 ms each, answered one at a time), so a still screen answers from here instead.
    private var cached: (frame: FrameStamp, attributes: Set<Int>, nodes: [Accessibility.Node])?

    /// Which frame the screen shows: the surface and its seed, which changes on every draw.
    private struct FrameStamp: Equatable { let surface: IOSurfaceID, seed: UInt32 }
    private func frameStamp() -> FrameStamp? {
        capture.currentSurface().map { FrameStamp(surface: IOSurfaceGetID($0), seed: IOSurfaceGetSeed($0)) }
    }

    public init(udid: String, deviceSet: String?) throws {
        guard let sim = Sim.device(udid: udid, deviceSet: deviceSet) else {
            throw EngineError("device_not_found", "no device \(udid)")
        }
        self.udid = udid
        self.sim = sim
        capture = Capture(device: sim)
        ax = Accessibility(device: sim)
        guard state == "Booted" else { throw EngineError("device_not_booted", "device is \(state)") }
        try capture.attach()
    }

    public var state: String { sim.value(forKey: "stateString") as? String ?? "unknown" }

    /// Runs `body` on the device's lane, so operations never interleave.
    public func run<T>(_ body: () throws -> T) throws -> T { try lane.sync(execute: body) }

    // MARK: screen

    public struct Screen {
        public let width: Double, height: Double, scale: Double, orientation: String
        public var json: [String: Any] { ["width": width, "height": height, "scale": scale, "orientation": orientation] }
    }

    public func screen() throws -> Screen {
        guard let type = sim.value(forKey: "deviceType") as? NSObject,
              let px = (type.value(forKey: "mainScreenSize") as? NSValue)?.sizeValue
        else { throw EngineError("device_not_found", "no screen size") }
        let scale = (type.value(forKey: "mainScreenScale") as? NSNumber)?.doubleValue ?? 3
        let surface = capture.currentSurface()
        let landscape = surface.map { IOSurfaceGetWidth($0) > IOSurfaceGetHeight($0) } ?? false
        return Screen(width: px.width / scale, height: px.height / scale, scale: scale,
                      orientation: landscape ? "landscape" : "portrait")
    }

    // MARK: input

    public func hid() throws -> DTUHID {
        cached = nil // input may change the tree before the next frame is drawn
        hidLock.lock(); defer { hidLock.unlock() }
        if let hidConnection, !hidConnection.dead { return hidConnection }
        do { hidConnection = try DTUHID.connect(device: sim) } catch {
            throw EngineError("input_unavailable", error.localizedDescription)
        }
        return hidConnection!
    }

    /// Waits until dtuhidd has taken everything sent so far.
    private func flush(_ h: DTUHID) throws {
        guard h.barrier(timeout: 2) else {
            hidLock.lock(); hidConnection = nil; hidLock.unlock()
            throw EngineError("input_unavailable", "dtuhidd did not acknowledge")
        }
    }

    private func unit(_ x: Double, _ y: Double, _ s: Screen) -> (Double, Double) {
        (min(max(x / s.width, 0), 1), min(max(y / s.height, 0), 1))
    }

    public func tap(x: Double, y: Double, holdMs: Double = 0, _ dl: Deadline = Deadline(ms: 5000)) throws {
        let s = try screen(), h = try hid(), (u, v) = unit(x, y, s)
        h.touch(u, v, phase: 0)
        // The finger lifts even when the hold is cancelled.
        do { if holdMs > 0 { try dl.sleep(holdMs / 1000) } } catch { h.touch(u, v, phase: 2); throw error }
        h.touch(u, v, phase: 2)
        try flush(h)
    }

    /// A drag from one point to another over `durationMs`, sent at 60 Hz. A cancel lifts the
    /// finger where it is.
    public func swipe(from: (Double, Double), to: (Double, Double), durationMs: Double = 300,
                      _ dl: Deadline = Deadline(ms: 30000)) throws {
        let s = try screen(), h = try hid()
        let steps = max(2, Int(durationMs / 16.7))
        let (u0, v0) = unit(from.0, from.1, s), (u1, v1) = unit(to.0, to.1, s)
        var at = (u0, v0)
        h.touch(u0, v0, phase: 0)
        do {
            for i in 1...steps {
                try dl.sleep(0.0167)
                let t = Double(i) / Double(steps)
                at = (u0 + (u1 - u0) * t, v0 + (v1 - v0) * t)
                h.touch(at.0, at.1, phase: 1)
            }
        } catch { h.touch(at.0, at.1, phase: 2); throw error }
        h.touch(at.0, at.1, phase: 2)
        try flush(h)
    }

    public func touch(x: Double, y: Double, phase: UInt64) throws {
        let s = try screen(), h = try hid(), (u, v) = unit(x, y, s)
        h.touch(u, v, phase: phase)
        try flush(h)
    }

    public func key(_ usage: UInt64) throws {
        let h = try hid()
        h.key(usage, down: true); h.key(usage, down: false)
        try flush(h)
    }

    public func button(_ name: String) throws {
        guard let b = Button(rawValue: name) else { throw EngineError("invalid_request", "unknown button \(name)") }
        let h = try hid()
        h.button(page: b.usage.page, usage: b.usage.code, down: true)
        h.button(page: b.usage.page, usage: b.usage.code, down: false)
        try flush(h)
    }

    /// Types US-keyboard text; nothing is sent when a character has no key.
    public func type(_ text: String) throws {
        let strokes: [KeyMap.Stroke]
        switch KeyMap.strokes(for: text) {
        case let .success(s): strokes = s
        case let .failure(e): throw EngineError("invalid_request", "no key types \"\(e.character)\"; paste it")
        }
        let h = try hid()
        for s in strokes {
            if s.shift { h.key(KeyMap.leftShift, down: true) }
            h.key(s.usage, down: true); h.key(s.usage, down: false)
            if s.shift { h.key(KeyMap.leftShift, down: false) }
        }
        try flush(h)
    }

    // MARK: accessibility

    /// The tree, from the cache when the screen has not drawn since it was read and `fresh`
    /// is false. A read during which the screen drew is used but not cached.
    func snapshot(_ dl: Deadline, attributes: [Int], fresh: Bool = false) throws -> [Accessibility.Node] {
        let before = frameStamp()
        if !fresh, let c = cached, let before, c.frame == before, c.attributes.isSuperset(of: attributes) {
            return c.nodes
        }
        let nodes = try ax.snapshot(dl, attributes: attributes)
        if let before, !nodes.isEmpty, frameStamp() == before {
            cached = (before, Set(attributes), nodes)
        } else {
            cached = nil
        }
        return nodes
    }

    /// The frontmost app's tree in AXe's `describe-ui --minimal-keys` shape. An empty read while
    /// an app launches is retried until the deadline, as the server's script retries AXe.
    public func describeUI(_ dl: Deadline, fresh: Bool = false) throws -> [[String: Any]] {
        while true {
            let tree = Accessibility.tree(try snapshot(dl, attributes: Accessibility.full, fresh: fresh))
            if !tree.isEmpty { return tree }
            try dl.check("timeout", "no accessibility tree")
            try dl.sleep(0.05)
        }
    }

    public struct Query {
        public var label: String?, id: String?, point: (Double, Double)?
        public init(label: String? = nil, id: String? = nil, point: (Double, Double)? = nil) {
            self.label = label; self.id = id; self.point = point
        }
    }

    /// The matches in one snapshot. A label or id keeps the outermost matches (a row, not its
    /// title); a point keeps the deepest element under it, as a finger would hit.
    private func matches(_ q: Query, in nodes: [Accessibility.Node]) -> [Accessibility.Node] {
        var hit = [Bool](repeating: false, count: nodes.count)
        var inHit = [Bool](repeating: false, count: nodes.count)
        var found: [Accessibility.Node] = []
        for (i, n) in nodes.enumerated() {
            if let p = n.parent { inHit[i] = hit[p] || inHit[p] }
            hit[i] = Self.matches(n.element, q)
        }
        if q.point != nil {
            if let i = nodes.indices.filter({ hit[$0] }).max(by: { nodes[$0].depth < nodes[$1].depth }) { found = [nodes[i]] }
        } else {
            // Matches stacked on one spot (a cell and the button inside it, which the tree does
            // not nest) are one target: keep the smallest, whose centre is the most precise.
            let outer = nodes.indices.filter { hit[$0] && !inHit[$0] }
            var kept: [Int] = []
            for i in outer.sorted(by: { Self.area(nodes[$0].element) < Self.area(nodes[$1].element) })
            where !kept.contains(where: { Self.rect(nodes[i].element).contains(Self.centre(nodes[$0].element)) }) {
                kept.append(i)
            }
            found = kept.sorted().map { nodes[$0] }
        }
        return found
    }

    static func area(_ n: [String: Any]) -> Double { let r = rect(n); return r.width * r.height }
    static func centre(_ n: [String: Any]) -> CGPoint { let r = rect(n); return CGPoint(x: r.midX, y: r.midY) }

    /// The elements matching `query`, waiting until at least one appears or the deadline
    /// (`element_not_found`).
    public func find(_ q: Query, _ dl: Deadline) throws -> [[String: Any]] {
        while true {
            let found = try readMatching(q, dl, attributes: Accessibility.full)
            if !found.isEmpty { return found.map(\.element) }
            try dl.check("element_not_found", "no element matches")
            try dl.sleep(0.05)
        }
    }

    private func readMatching(_ q: Query, _ dl: Deadline, attributes: [Int]) throws -> [Accessibility.Node] {
        do { return matches(q, in: try snapshot(dl, attributes: attributes)) } catch let e as EngineError where e.code == "timeout" {
            throw EngineError("element_not_found", "no element matches")
        }
    }

    static func matches(_ n: [String: Any], _ q: Device.Query) -> Bool {
        // The application element carries the app's name and holds everything else, so as a
        // match it would shadow a back button of the same name.
        if n["role"] as? String == "AXApplication" { return false }
        if let id = q.id { return n["AXUniqueId"] as? String == id }
        if let label = q.label { return n["AXLabel"] as? String == label }
        if let (x, y) = q.point {
            let f = rect(n)
            return f.contains(CGPoint(x: x, y: y)) && f.width > 0
        }
        return false
    }

    static func rect(_ n: [String: Any]) -> CGRect {
        let f = n["frame"] as? [String: Any] ?? [:]
        func d(_ k: String) -> Double { (f[k] as? NSNumber)?.doubleValue ?? 0 }
        return CGRect(x: d("x"), y: d("y"), width: d("width"), height: d("height"))
    }

    /// Taps the element `q` names once it is actionable: exactly one match whose centre is on
    /// screen, enabled, and not moving. Until the deadline it waits for those (a pushed screen
    /// sliding in, a button enabling), so callers need no `settle` first. Then it throws
    /// `element_not_found`, `ambiguous` or `element_disabled` with the candidates.
    public func tap(_ q: Query, _ dl: Deadline) throws -> [String: Any] {
        let s = try screen()
        let bounds = CGRect(x: 0, y: 0, width: s.width, height: s.height)
        var last = EngineError("element_not_found", "no element matches")
        while true {
            do {
                if let el = try actionable(q, bounds, dl, &last) {
                    let r = Self.rect(el.element)
                    try tap(x: r.midX, y: r.midY)
                    return el.element
                }
                try dl.check()
            } catch let e as EngineError where e.code == "timeout" {
                throw last // the deadline cut a read short; report what we last saw
            }
            // Ambiguous and disabled may resolve as the screen changes; a missing element may appear.
            try dl.sleep(0.016)
        }
    }

    /// The single on-screen, enabled, still element `q` names, or nil with `last` saying why not.
    private func actionable(_ q: Query, _ bounds: CGRect, _ dl: Deadline, _ last: inout EngineError) throws -> Accessibility.Node? {
        let seed = capture.currentSurface().map(IOSurfaceGetSeed)
        let all = matches(q, in: try snapshot(dl, attributes: Accessibility.lean))
        let onScreen = all.filter { bounds.contains(Self.centre($0.element)) }
        guard let el = onScreen.first else {
            last = all.isEmpty ? EngineError("element_not_found", "no element matches")
                : EngineError("element_not_found", "the element is off screen", candidates: all.map(\.element))
            return nil
        }
        if onScreen.count > 1 {
            last = EngineError("ambiguous", "\(onScreen.count) elements match", candidates: onScreen.map(\.element))
        } else if !(el.element["enabled"] as? Bool ?? true) {
            last = EngineError("element_disabled", "element is disabled", candidates: [el.element])
        } else if try isStill(el, since: seed, dl) {
            return el
        } else {
            last = EngineError("timeout", "the element kept moving", candidates: [el.element])
        }
        return nil
    }

    /// Whether the element is where the snapshot saw it. If no frame was drawn while the
    /// snapshot was read, nothing moved; otherwise its frame is read again one frame later.
    private func isStill(_ n: Accessibility.Node, since seed: UInt32?, _ dl: Deadline) throws -> Bool {
        if let seed, let now = capture.currentSurface().map(IOSurfaceGetSeed), now == seed { return true }
        try dl.sleep(0.016)
        return try ax.frame(of: n.object, dl) == Self.rect(n.element)
    }

    // MARK: framebuffer

    /// Waits until the screen has not changed for `quietMs`. Returns how long that took.
    public func settle(quietMs: Double, _ dl: Deadline) throws -> Double {
        let start = nowMs()
        guard let s = capture.currentSurface() else { throw EngineError("device_not_booted", "no framebuffer") }
        var seed = IOSurfaceGetSeed(s), since = nowMs()
        while nowMs() - since < quietMs {
            try dl.check("timeout", "screen kept changing")
            try dl.sleep(0.008)
            let now = IOSurfaceGetSeed(s)
            if now != seed { seed = now; since = nowMs() }
        }
        return nowMs() - start
    }

    /// The framebuffer encoded as PNG or JPEG, scaled by `scale` (1 is native pixels).
    public func screenshot(format: String = "png", scale: Double = 1, quality: Double = 0.8) throws -> Data {
        guard let s = capture.currentSurface() else { throw EngineError("device_not_booted", "no framebuffer") }
        IOSurfaceLock(s, .readOnly, nil); defer { IOSurfaceUnlock(s, .readOnly, nil) }
        let w = IOSurfaceGetWidth(s), h = IOSurfaceGetHeight(s), bpr = IOSurfaceGetBytesPerRow(s)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let src = CGContext(data: IOSurfaceGetBaseAddress(s), width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: bpr, space: cs, bitmapInfo: info),
              var image = src.makeImage()
        else { throw EngineError("screenshot_failed", "could not read the framebuffer") }
        if scale != 1 {
            let sw = max(1, Int(Double(w) * scale)), sh = max(1, Int(Double(h) * scale))
            guard let dst = CGContext(data: nil, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: cs, bitmapInfo: info) else { throw EngineError("screenshot_failed", "scale") }
            dst.interpolationQuality = .medium
            dst.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))
            image = dst.makeImage()!
        }
        let out = NSMutableData()
        let uti = (format == "jpeg" ? UTType.jpeg : UTType.png).identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(out, uti, 1, nil) else { throw EngineError("screenshot_failed", "encoder") }
        CGImageDestinationAddImage(dest, image, format == "jpeg" ? [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary : nil)
        guard CGImageDestinationFinalize(dest) else { throw EngineError("screenshot_failed", "encode") }
        return out as Data
    }

    // MARK: health

    public func ping() -> [String: Any] {
        let hidOK = (try? hid()).map { $0.barrier(timeout: 1) } ?? false
        return ["state": state, "hid": hidOK]
    }
}
