import Foundation

/// When an operation must stop: at `date`, or as soon as `cancel()` is called, for example
/// because the client that asked for it went away. Every wait in the engine goes through one,
/// so a cancelled operation stops within a few milliseconds and throws `cancelled`.
public final class Deadline: @unchecked Sendable {
    public let date: Date
    private let lock = NSLock()
    private var cancelled = false

    public init(_ date: Date) { self.date = date }
    public convenience init(ms: Double) { self.init(Date().addingTimeInterval(ms / 1000)) }

    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    /// Stops the operation using this deadline. Safe from any thread, any number of times.
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }

    /// Throws `cancelled` once cancelled, and `code` once past the date.
    func check(_ code: String = "timeout", _ message: String = "deadline passed") throws {
        if isCancelled { throw EngineError("cancelled", "the operation was cancelled") }
        if Date() >= date { throw EngineError(code, message) }
    }

    /// Waits for `sem`: true when signalled, false at the date (or after `max` seconds).
    /// Waits in 2 ms slices, so a cancel throws `cancelled` within about 2 ms; a signal ends
    /// the wait at once.
    func wait(_ sem: DispatchSemaphore, max: TimeInterval = .infinity) throws -> Bool {
        let end = DispatchTime.now() + Swift.max(0, Swift.min(date.timeIntervalSinceNow, max))
        while true {
            if isCancelled { throw EngineError("cancelled", "the operation was cancelled") }
            let slice = Swift.min(end, DispatchTime.now() + .milliseconds(2))
            if sem.wait(timeout: slice) == .success { return true }
            if DispatchTime.now() >= end { return false }
        }
    }

    /// Sleeps `seconds`, or until cancelled (which throws).
    func sleep(_ seconds: TimeInterval) throws {
        _ = try wait(DispatchSemaphore(value: 0), max: seconds)
    }
}
