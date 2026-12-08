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

    /// Opens the tunnel's WebSocket: its HTTP status, nil when there was none, and the channel, only for a 101.
    typealias Connect = @Sendable () async throws -> (status: Int?, channel: SandboxForwardChannel?)

    private let connect: Connect
    private var connecting: (generation: Int, task: Task<Connecting, Never>)?
    private var generation = 0
    private var unsupported = false

    /// `connect` opens the tunnel's WebSocket, with a fresh token each time.
    init(connect: @escaping Connect) {
        self.connect = connect
    }

    /// Opens a stream for the connection `connectURL` (`SandboxPortForward.connectURL`) names: its `session` and, for
    /// a reverse forward's connection, its `connection`.
    func open(_ connectURL: URL) async -> Opened {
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
                switch await tunnel.open(request) {
                case let .opened(stream, session):
                    return .stream(stream, session: session)
                case let .refused(status):
                    return .refused(status)
                case .retry:
                    continue
                }
            }
        }
        return .refused(nil)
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
                    return .connected(SandboxPortTunnelConnection(socket: socket))
                } catch {
                    return .failed(error)
                }
            })
        }
    }
}

/// One tunnel WebSocket and its streams. Each message is a kind byte, a big-endian `UInt32` stream ID and the
/// payload: `O` opens a stream (JSON `session` and `connection`), which the server answers with `S` (JSON `session`)
/// or `E` (JSON `status` and `code`); `D` carries bytes and `C` closes a stream, both ways.
final class SandboxPortTunnelConnection: @unchecked Sendable {
    enum Open {
        case opened(SandboxForwardChannel, session: String?)
        case refused(Int?)
        /// The tunnel ended or expired before the stream opened; open it on another.
        case retry
    }

    static let open: UInt8 = 0x4F // "O"
    static let opened: UInt8 = 0x53 // "S"
    static let error: UInt8 = 0x45 // "E"
    static let data: UInt8 = 0x44 // "D"
    static let close: UInt8 = 0x43 // "C"

    private struct Answer: Decodable {
        let session: String?
        let status: Int?
        let code: String?
    }

    private let socket: SandboxForwardChannel
    private let lock = NSLock()
    private var lastID: UInt32 = 0
    private var opening: [UInt32: CheckedContinuation<Open, Never>] = [:]
    private var streams: [UInt32: AsyncThrowingStream<Data, Error>.Continuation] = [:]
    private var ended = false
    private var expired = false

    init(socket: SandboxForwardChannel) {
        self.socket = socket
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

    func open(_ request: [String: String]) async -> Open {
        let payload = (try? JSONEncoder().encode(request)) ?? Data("{}".utf8)
        return await withCheckedContinuation { continuation in
            let id: UInt32? = lock.withLock {
                guard !ended, !expired else { return nil }
                lastID += 1
                opening[lastID] = continuation
                return lastID
            }
            guard let id else { return continuation.resume(returning: .retry) }
            Task {
                do {
                    try await socket.send(Self.message(Self.open, id, payload))
                } catch {
                    lock.withLock { opening.removeValue(forKey: id) }?.resume(returning: .retry)
                }
            }
        }
    }

    fileprivate func send(_ id: UInt32, _ data: Data) async throws {
        guard lock.withLock({ streams[id] != nil }) else { throw SandboxWebSocket.Closed() }
        try await socket.send(Self.message(Self.data, id, data))
    }

    fileprivate func close(_ id: UInt32) {
        guard let stream = lock.withLock({ streams.removeValue(forKey: id) }) else { return }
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
                let session = (try? JSONDecoder().decode(Answer.self, from: payload))?.session
                let (messages, continuation) = AsyncThrowingStream.makeStream(of: Data.self)
                let waiter = lock.withLock {
                    let waiter = opening.removeValue(forKey: id)
                    if waiter != nil { streams[id] = continuation }
                    return waiter
                }
                waiter?.resume(returning: .opened(
                    SandboxPortTunnelStream(id: id, tunnel: self, messages: messages),
                    session: session
                ))
            case Self.error:
                let answer = try? JSONDecoder().decode(Answer.self, from: payload)
                let expired = answer?.code == "tunnel_expired"
                let waiter = lock.withLock {
                    if expired { self.expired = true }
                    return opening.removeValue(forKey: id)
                }
                waiter?.resume(returning: expired ? .retry : .refused(answer?.status))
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
            waiter.resume(returning: .retry)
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
