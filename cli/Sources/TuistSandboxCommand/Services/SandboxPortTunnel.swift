import Foundation

/// What carries one forwarded connection: a WebSocket of its own, or a stream of a `SandboxPortTunnel`.
protocol SandboxForwardChannel: AnyObject, Sendable {
    func send(_ data: Data) async throws
    /// The next message; throws once the channel ended.
    func receive() async throws -> Data
    func close()
}

extension SandboxWebSocket: SandboxForwardChannel {}

/// Many forwarded connections over one WebSocket to `GET .../sandboxes/:id/ports/:port/tunnel`
/// (`TuistWeb.SandboxPortTunnelWebSock`), so a new local connection costs one round trip on a WebSocket that is
/// already open instead of a new WebSocket's handshakes: from New Zealand that was about 0.9 s per connection. A
/// server without tunnels answers 404, and connections then get their own WebSockets. A tunnel that dropped is
/// replaced when the next connection opens or resumes.
actor SandboxPortTunnel {
    enum Opened {
        /// The stream, and the session the host made resumable, when the host has sessions.
        case stream(SandboxForwardChannel, session: String?)
        /// A new session's stream, opened with `early`, which carries bytes before the server's `answer`.
        case early(SandboxForwardChannel, answer: SandboxPortTunnelAnswer)
        /// The server refused the connection or the tunnel, with the HTTP status when there was one.
        case refused(Int?)
        case failed(Error)
        /// The server has no tunnels.
        case unsupported
    }

    private enum Connecting {
        case connected(SandboxPortTunnelConnection)
        case refused(Int?)
        case failed(Error)
        case unsupported
    }

    /// Opens the tunnel's WebSocket: its HTTP status, nil when there was none, the channel, only for a 101, and
    /// whether the server holds a stream's bytes sent before its answer (`x-tuist-tunnel-features: early-data`).
    typealias Connect = @Sendable () async throws -> (status: Int?, channel: SandboxForwardChannel?, earlyData: Bool)

    private let connect: Connect
    private var connecting: (generation: Int, task: Task<Connecting, Never>)?
    private var generation = 0
    private var unsupported = false
    /// Cleared once the host refused early bytes: it has no sessions to read them as.
    private var earlyData = true

    /// `connect` opens the tunnel's WebSocket, with a fresh token each time.
    init(connect: @escaping Connect) {
        self.connect = connect
    }

    /// Opens a stream for the connection `connectURL` (`SandboxPortForward.connectURL`) names: its `session` and, for
    /// a reverse forward's connection, its `connection`. With `early`, a new session's stream comes back before the
    /// server answered when the server allows it, so its first bytes reach the sandbox a round trip sooner.
    func open(_ connectURL: URL, early: Bool = false) async -> Opened {
        let items = URLComponents(url: connectURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var request: [String: String] = [:]
        for name in ["session", "connection"] {
            if let value = items.first(where: { $0.name == name })?.value { request[name] = value }
        }
        // A tunnel past its open window, or one that dropped while the stream opened, is replaced once.
        for _ in 0 ..< 2 {
            switch await connection() {
            case .unsupported:
                return .unsupported
            case let .refused(status):
                return .refused(status)
            case let .failed(error):
                return .failed(error)
            case let .connected(tunnel):
                let sendEarly = early && earlyData && tunnel.earlyData && request["session"] == "new"
                guard let (stream, answer) = await tunnel.open(request, early: sendEarly) else { continue }
                if sendEarly { return .early(stream, answer: answer) }
                switch await answer.value {
                case let .opened(session):
                    return .stream(stream, session: session)
                case let .refused(status, _):
                    return .refused(status)
                case .expired, .dropped:
                    continue
                }
            }
        }
        return .refused(nil)
    }

    /// Opens the tunnel ahead of the first connection, so that connection skips the WebSocket's handshakes.
    func warm() async {
        _ = await connection()
    }

    /// Opens later streams without early bytes: the host answered `sessions_unsupported`.
    func refuseEarlyData() {
        earlyData = false
    }

    /// The open tunnel, connecting one when there is none. Callers that arrive while it connects share that attempt.
    private func connection() async -> Connecting {
        while true {
            if unsupported { return .unsupported }
            if let current = connecting {
                let result = await current.task.value
                switch result {
                case let .connected(tunnel) where tunnel.isUsable:
                    return result
                case .unsupported:
                    unsupported = true
                    return result
                default:
                    if connecting?.generation == current.generation { connecting = nil }
                    // A tunnel that ended or expired is replaced; a failed attempt fails its callers only.
                    if case .connected = result { continue }
                    return result
                }
            }
            generation += 1
            let connect = connect
            connecting = (generation, Task {
                do {
                    let opened = try await connect()
                    guard let socket = opened.channel else {
                        return opened.status == 404 ? .unsupported : .refused(opened.status)
                    }
                    return .connected(SandboxPortTunnelConnection(socket: socket, earlyData: opened.earlyData))
                } catch {
                    return .failed(error)
                }
            })
        }
    }
}

/// The server's answer to opening a stream, which comes once.
final class SandboxPortTunnelAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: SandboxPortTunnelConnection.Answer?
    private var waiters: [CheckedContinuation<SandboxPortTunnelConnection.Answer, Never>] = []

    var value: SandboxPortTunnelConnection.Answer {
        get async {
            await withCheckedContinuation { continuation in
                let ready: SandboxPortTunnelConnection.Answer? = lock.withLock {
                    if answer == nil { waiters.append(continuation) }
                    return answer
                }
                if let ready { continuation.resume(returning: ready) }
            }
        }
    }

    /// Sets the answer; later ones are ignored.
    func fulfill(_ answer: SandboxPortTunnelConnection.Answer) {
        let waiters: [CheckedContinuation<SandboxPortTunnelConnection.Answer, Never>] = lock.withLock {
            guard self.answer == nil else { return [] }
            self.answer = answer
            defer { self.waiters = [] }
            return self.waiters
        }
        for waiter in waiters {
            waiter.resume(returning: answer)
        }
    }
}

/// One tunnel WebSocket and its streams. Each message is a kind byte, a big-endian `UInt32` stream ID and the
/// payload: `O` opens a stream (JSON `session`, `connection` and `early`), which the server answers with `S` (JSON
/// `session`) or `E` (JSON `status` and `code`); `D` carries bytes and `C` closes a stream, both ways. After an early
/// open, `D` may follow before the answer.
final class SandboxPortTunnelConnection: @unchecked Sendable {
    enum Answer: Sendable {
        case opened(session: String?)
        case refused(Int?, code: String?)
        /// The tunnel is past its open window; nothing reached the host, so the stream opens on another.
        case expired
        /// The tunnel ended before the answer; an early stream's bytes may have reached the host.
        case dropped
    }

    static let open: UInt8 = 0x4F // "O"
    static let opened: UInt8 = 0x53 // "S"
    static let error: UInt8 = 0x45 // "E"
    static let data: UInt8 = 0x44 // "D"
    static let close: UInt8 = 0x43 // "C"

    private struct Reply: Decodable {
        let session: String?
        let status: Int?
        let code: String?
    }

    /// Whether the server holds a stream's bytes sent before its answer.
    let earlyData: Bool
    private let socket: SandboxForwardChannel
    private let lock = NSLock()
    private var lastID: UInt32 = 0
    private var opening: [UInt32: SandboxPortTunnelAnswer] = [:]
    private var streams: [UInt32: AsyncThrowingStream<Data, Error>.Continuation] = [:]
    private var ended = false
    private var expired = false

    init(socket: SandboxForwardChannel, earlyData: Bool = false) {
        self.socket = socket
        self.earlyData = earlyData
        Task { await self.receiveMessages() }
    }

    /// Whether new streams can open on it.
    var isUsable: Bool {
        lock.withLock { !ended && !expired }
    }

    static func message(_ kind: UInt8, _ id: UInt32, _ payload: Data = Data()) -> Data {
        var message = Data([kind])
        withUnsafeBytes(of: id.bigEndian) { message.append(contentsOf: $0) }
        message.append(payload)
        return message
    }

    /// Sends `O` and returns the stream with the server's answer to come, or nil when the tunnel opens no more streams.
    /// The stream takes bytes at once, but only an `early` open may send any before the answer.
    func open(_ request: [String: String], early: Bool) async -> (SandboxForwardChannel, SandboxPortTunnelAnswer)? {
        var body: [String: Any] = request
        if early { body["early"] = true }
        let payload = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data("{}".utf8)
        let (messages, continuation) = AsyncThrowingStream.makeStream(of: Data.self)
        let answer = SandboxPortTunnelAnswer()
        let id: UInt32? = lock.withLock {
            guard !ended, !expired else { return nil }
            lastID += 1
            opening[lastID] = answer
            streams[lastID] = continuation
            return lastID
        }
        guard let id else { return nil }
        do {
            try await socket.send(Self.message(Self.open, id, payload))
        } catch {
            lock.withLock {
                opening[id] = nil
                streams[id] = nil
            }
            continuation.finish(throwing: SandboxWebSocket.Closed())
            return nil
        }
        return (SandboxPortTunnelStream(id: id, tunnel: self, messages: messages), answer)
    }

    fileprivate func send(_ id: UInt32, _ data: Data) async throws {
        guard lock.withLock({ streams[id] != nil }) else { throw SandboxWebSocket.Closed() }
        try await socket.send(Self.message(Self.data, id, data))
    }

    fileprivate func close(_ id: UInt32) {
        let (stream, waiter) = lock.withLock { (streams.removeValue(forKey: id), opening.removeValue(forKey: id)) }
        waiter?.fulfill(.dropped)
        guard let stream else { return }
        stream.finish(throwing: SandboxWebSocket.Closed())
        Task { try? await socket.send(Self.message(Self.close, id)) }
    }

    private func receiveMessages() async {
        while let message = try? await socket.receive() {
            guard message.count >= 5 else { continue }
            let bytes = [UInt8](message.prefix(5))
            let id = bytes[1 ... 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let payload = Data(message.dropFirst(5))
            switch bytes[0] {
            case Self.opened:
                let session = (try? JSONDecoder().decode(Reply.self, from: payload))?.session
                lock.withLock { opening.removeValue(forKey: id) }?.fulfill(.opened(session: session))
            case Self.error:
                let reply = try? JSONDecoder().decode(Reply.self, from: payload)
                let expired = reply?.code == "tunnel_expired"
                let (waiter, stream) = lock.withLock {
                    if expired { self.expired = true }
                    guard let waiter = opening.removeValue(forKey: id) else {
                        return (SandboxPortTunnelAnswer?.none, AsyncThrowingStream<Data, Error>.Continuation?.none)
                    }
                    return (waiter, streams.removeValue(forKey: id))
                }
                stream?.finish(throwing: SandboxWebSocket.Closed())
                waiter?.fulfill(expired ? .expired : .refused(reply?.status, code: reply?.code))
            case Self.data:
                lock.withLock { streams[id] }?.yield(payload)
            case Self.close:
                lock.withLock { streams.removeValue(forKey: id) }?.finish(throwing: SandboxWebSocket.Closed())
            default:
                continue
            }
        }
        let (waiters, open) = lock.withLock {
            ended = true
            defer {
                opening = [:]
                streams = [:]
            }
            return (Array(opening.values), Array(streams.values))
        }
        for waiter in waiters {
            waiter.fulfill(.dropped)
        }
        for stream in open {
            stream.finish(throwing: SandboxWebSocket.Closed())
        }
        socket.close()
    }
}

/// One forwarded connection on a tunnel. Like a WebSocket of its own, `receive` throws once either side closed it or
/// the tunnel dropped.
private final class SandboxPortTunnelStream: SandboxForwardChannel, @unchecked Sendable {
    private let id: UInt32
    private let tunnel: SandboxPortTunnelConnection
    private var iterator: AsyncThrowingStream<Data, Error>.AsyncIterator

    init(id: UInt32, tunnel: SandboxPortTunnelConnection, messages: AsyncThrowingStream<Data, Error>) {
        self.id = id
        self.tunnel = tunnel
        iterator = messages.makeAsyncIterator()
    }

    func send(_ data: Data) async throws {
        try await tunnel.send(id, data)
    }

    func receive() async throws -> Data {
        guard let data = try await iterator.next() else { throw SandboxWebSocket.Closed() }
        return data
    }

    func close() {
        tunnel.close(id)
    }
}
