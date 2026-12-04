import Foundation

/// The records a resumable forward's WebSocket carries (tart-kubelet's `internal/macosandbox/sessions.go`): one type
/// byte, a big-endian `UInt32` payload length, then the payload. Frames do not align with records.
enum SandboxForwardRecord {
    static let resume: UInt8 = 0x52 // "R": the stream bytes received so far; the other side sends again from there.
    static let data: UInt8 = 0x44 // "D": stream bytes.
    static let ack: UInt8 = 0x41 // "A": the stream bytes received so far, which the other side forgets.
    static let fin: UInt8 = 0x46 // "F": the sender's stream ended.
    static let maxPayload = 64 << 10

    static func encode(_ kind: UInt8, _ payload: Data = Data()) -> Data {
        var record = Data([kind])
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { record.append(contentsOf: $0) }
        record.append(payload)
        return record
    }

    static func encode(_ kind: UInt8, count: UInt64) -> Data {
        withUnsafeBytes(of: count.bigEndian) { encode(kind, Data($0)) }
    }

    static func count(_ payload: Data) -> UInt64? {
        guard payload.count == 8 else { return nil }
        return payload.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    /// Splits a byte stream into records.
    struct Parser {
        private var buffer = Data()

        struct Invalid: Error {}

        mutating func append(_ data: Data) {
            buffer.append(data)
        }

        /// The next whole record, nil until one arrived.
        mutating func next() throws -> (kind: UInt8, payload: Data)? {
            guard buffer.count >= 5 else { return nil }
            let start = buffer.startIndex
            let length = buffer[start + 1 ..< start + 5].reduce(0) { $0 << 8 | Int($1) }
            guard length <= SandboxForwardRecord.maxPayload else { throw Invalid() }
            guard buffer.count >= 5 + length else { return nil }
            let record = (buffer[start], Data(buffer[start + 5 ..< start + 5 + length]))
            buffer = Data(buffer[(start + 5 + length)...])
            return record
        }
    }
}

/// What one forwarded connection keeps across the WebSockets that carry it: the local bytes the sandbox has not
/// acknowledged, and how many of the sandbox's bytes reached the local connection.
final class SandboxForwardSession: @unchecked Sendable {
    /// At most this many unacknowledged local bytes are held; reading the local connection waits beyond it.
    static let bufferLimit = 4 << 20

    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Bool, Never>] = []
    private var pending = Data()
    private var pendingBase: UInt64 = 0
    private var localEnded = false
    private var received: UInt64 = 0
    private var closed = false

    /// Bytes of the sandbox's stream written to the local connection.
    var receivedCount: UInt64 {
        lock.withLock { received }
    }

    func didReceive(_ count: Int) {
        lock.withLock { received += UInt64(count) }
    }

    /// Holds bytes the local connection sent until the sandbox acknowledges them; waits while the buffer is full.
    func append(_ data: Data) async {
        await wait { $0.pending.count < Self.bufferLimit || $0.closed }
        change { $0.pending.append(data) }
    }

    func endLocal() {
        change { $0.localEnded = true }
    }

    /// Forgets the local bytes before `offset`, which the sandbox received.
    func acknowledge(_ offset: UInt64) {
        change { session in
            guard offset > session.pendingBase, offset <= session.pendingBase + UInt64(session.pending.count) else { return }
            session.pending = Data(session.pending.dropFirst(Int(offset - session.pendingBase)))
            session.pendingBase = offset
        }
    }

    /// Local bytes from `offset` (at most `limit` of them), and whether the local stream ends after them. Waits until
    /// there is something to send, with fewer than `window` bytes sent but not acknowledged, or `stop` returns true.
    /// An offset before what the sandbox acknowledged starts from there.
    func next(
        from offset: UInt64,
        limit: Int,
        window: Int = .max,
        stop: @escaping @Sendable () -> Bool
    ) async -> (offset: UInt64, data: Data, ended: Bool)? {
        await wait { session in
            let from = max(offset, session.pendingBase)
            let unsent = from < session.pendingBase + UInt64(session.pending.count)
            return stop() || session.closed
                || (unsent ? from - session.pendingBase < UInt64(window) : session.localEnded)
        }
        return lock.withLock {
            if stop() || closed { return nil }
            let from = max(offset, pendingBase)
            let start = Int(from - pendingBase)
            let data = Data(pending.dropFirst(start).prefix(min(limit, max(0, window - start))))
            let ended = localEnded && start + data.count == pending.count
            return (from, data, ended)
        }
    }

    /// Wakes waiters so they see a change outside the session, such as a WebSocket ending.
    func poke() {
        change { _ in }
    }

    func close() {
        change { $0.closed = true }
    }

    private func change(_ body: (SandboxForwardSession) -> Void) {
        let woken: [CheckedContinuation<Bool, Never>] = lock.withLock {
            body(self)
            defer { waiters = [] }
            return waiters
        }
        for waiter in woken {
            // The waiter checks its condition again.
            waiter.resume(returning: false)
        }
    }

    private func wait(until ready: @escaping (SandboxForwardSession) -> Bool) async {
        while true {
            let done: Bool = await withCheckedContinuation { continuation in
                lock.lock()
                if ready(self) {
                    lock.unlock()
                    continuation.resume(returning: true)
                } else {
                    waiters.append(continuation)
                    lock.unlock()
                }
            }
            if done { return }
        }
    }
}

/// A flag one task sets and others read.
final class SandboxForwardFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.withLock { value }
    }

    func set() {
        lock.withLock { value = true }
    }
}
