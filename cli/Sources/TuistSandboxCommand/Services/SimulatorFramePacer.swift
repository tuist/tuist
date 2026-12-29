/// Shows a cloud simulator's frames as evenly as simstream captured them, however unevenly the network delivers them.
///
/// Like WebRTC's jitter buffer: a frame's transit is when it was ready to show here minus when simstream captured it,
/// which also holds the offset between the two Macs' clocks. A frame is due at its capture time plus the shortest
/// transit seen in the last two seconds plus the spread of transits above it (their 95th percentile), so a frame the
/// network held up is still on time and frames reach the screen spaced as they were captured. The spread is capped,
/// past which a late frame shows late instead of every frame showing late. When the network calms down, the delay
/// shrinks by half a millisecond a frame, too little to see; when it gets worse, it grows at once.
struct SimulatorFramePacer<Frame> {
    static var window: Double { 2 }
    static var maxDelay: Double { 0.06 }
    /// Frames waiting for their time. Past this many, as when the window is hidden and nothing is shown, the oldest
    /// go, so the decoder gets its buffers back.
    static var maxPending: Int { 8 }

    private var transits: [(arrived: Double, transit: Double)] = []
    private var pending: [(frame: Frame, due: Double)] = []
    private var offset: Double?
    /// How long frames wait beyond the shortest transit, in seconds: the jitter the pacer absorbs.
    private(set) var delay: Double = 0

    /// Adds a frame captured at `captured` on simstream's clock and ready at `arrived` on this Mac's, both in seconds.
    mutating func add(_ frame: Frame, captured: Double, arrived: Double) {
        transits.append((arrived, arrived - captured))
        if let stale = transits.firstIndex(where: { $0.arrived >= arrived - Self.window }), stale > 0 {
            transits.removeFirst(stale)
        }
        let base = transits.map(\.transit).min() ?? 0
        let spreads = transits.map { $0.transit - base }.sorted()
        let target = base + min(spreads[Int(Double(spreads.count - 1) * 0.95)], Self.maxDelay)
        let shrunk = offset.map { target < $0 ? max(target, $0 - 0.0005) : target } ?? target
        // A slow first frame, such as the key frame the decoder starts on, must not hold the rest back past the cap.
        offset = min(shrunk, base + Self.maxDelay)
        delay = (offset ?? base) - base
        pending.append((frame, captured + (offset ?? 0)))
        if pending.count > Self.maxPending { pending.removeFirst(pending.count - Self.maxPending) }
    }

    /// The newest frame due by `time`, dropping the older ones it replaces; nil when none is due yet.
    mutating func frame(dueBy time: Double) -> Frame? {
        var due: Frame?
        while let first = pending.first, first.due <= time {
            due = first.frame
            pending.removeFirst()
        }
        return due
    }

    var isEmpty: Bool { pending.isEmpty }

    /// Forgets the transits, as after reconnecting, when the path, and with it the transit, can change.
    mutating func reset() {
        transits = []
        pending = []
        offset = nil
        delay = 0
    }
}
