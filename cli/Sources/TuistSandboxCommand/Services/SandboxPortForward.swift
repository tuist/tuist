import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

#if os(Windows)
    import WinSDK

    typealias ForwardSocket = SOCKET
    private let invalidSocket = INVALID_SOCKET
    private let winsockStatus: Int32 = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data)
    }()

    private var socketError: Int32 { WSAGetLastError() }
    private func reasonForError(_ error: Int32) -> String { "Winsock error \(error)" }
    private func closeSocket(_ fd: ForwardSocket) { closesocket(fd) }
#else
    typealias ForwardSocket = Int32
    private let invalidSocket: ForwardSocket = -1
    private var socketError: Int32 { errno }
    private func reasonForError(_ error: Int32) -> String { String(cString: strerror(error)) }
    private func closeSocket(_ fd: ForwardSocket) { close(fd) }
#endif

enum SandboxPortForwardError: LocalizedError, Equatable {
    case invalidPorts(String)
    case invalidReverseTarget(String)
    case listenFailed(Int, String)
    case dialFailed(String, Int, String)
    case reverseRefused(String)

    var errorDescription: String? {
        switch self {
        case let .invalidPorts(value):
            return "\(value) is not a port: pass the sandbox port, such as 3200, or LOCAL:SANDBOX, such as 8080:3200 "
                + "(0 as the local port picks a free one)."
        case let .invalidReverseTarget(value):
            return "\(value) is not a reverse forward: pass SANDBOX_PORT:HOST:PORT, such as 8443:test-env.internal:443, "
                + "or SANDBOX_PORT:PORT for a port on this machine's loopback."
        case let .listenFailed(port, reason):
            return "Could not listen on 127.0.0.1:\(port): \(reason)"
        case let .dialFailed(host, port, reason):
            return "Could not connect to \(host):\(port): \(reason)"
        case let .reverseRefused(reason):
            return "The sandbox did not start listening: \(reason)"
        }
    }
}

/// Forwards connections to a port on this machine's loopback to a port on a sandbox's own loopback. Each accepted
/// connection is a stream of a shared `SandboxPortTunnel` or, on servers without tunnels, opens one WebSocket to
/// `GET .../sandboxes/:id/ports/:port/connect`, whose binary frames carry its bytes (`TuistWeb.SandboxPortWebSock`).
/// A WebSocket has no half close, so either side's end of stream closes both.
/// `serveReverse` forwards the other way, from a port the sandbox listens on to a target this machine reaches.
struct SandboxPortForward {
    /// The local and sandbox ports of `PORT` or `LOCAL:SANDBOX`.
    static func ports(_ value: String) throws -> (local: Int, sandbox: Int) {
        let parts: [Int?] = value.split(separator: ":", omittingEmptySubsequences: false).map { Int(String($0)) }
        switch parts.count {
        case 1:
            if let port = parts[0], (1 ... 65535).contains(port) { return (port, port) }
        case 2:
            if let local = parts[0], let sandbox = parts[1], (0 ... 65535).contains(local), (1 ... 65535).contains(sandbox) {
                return (local, sandbox)
            }
        default:
            break
        }
        throw SandboxPortForwardError.invalidPorts(value)
    }

    /// The sandbox port, target host and target port of a reverse forward's `SANDBOX_PORT:HOST:PORT`, or of
    /// `SANDBOX_PORT:PORT` for this machine's loopback. An IPv6 host goes in brackets, as in `8443:[::1]:443`.
    static func reverseTarget(_ value: String) throws -> (sandbox: Int, host: String, port: Int) {
        guard let first = value.firstIndex(of: ":"), let last = value.lastIndex(of: ":") else {
            throw SandboxPortForwardError.invalidReverseTarget(value)
        }
        var host = first == last ? "127.0.0.1" : String(value[value.index(after: first) ..< last])
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        } else if host.contains(":") || host.contains("[") || host.contains("]") {
            // An IPv6 host goes in brackets, so the colons stay unambiguous.
            throw SandboxPortForwardError.invalidReverseTarget(value)
        }
        guard let sandbox = Int(value[..<first]), let port = Int(value[value.index(after: last)...]),
              (1 ... 65535).contains(sandbox), (1 ... 65535).contains(port), !host.isEmpty
        else { throw SandboxPortForwardError.invalidReverseTarget(value) }
        return (sandbox, host, port)
    }

    static func connectURL(
        serverURL: URL,
        accountHandle: String,
        sandboxID: String,
        port: Int,
        connection: String? = nil
    ) -> URL {
        portURL(
            serverURL: serverURL,
            accountHandle: accountHandle,
            sandboxID: sandboxID,
            port: port,
            action: "connect",
            connection: connection
        )
    }

    static func tunnelURL(serverURL: URL, accountHandle: String, sandboxID: String, port: Int) -> URL {
        portURL(serverURL: serverURL, accountHandle: accountHandle, sandboxID: sandboxID, port: port, action: "tunnel")
    }

    static func listenURL(serverURL: URL, accountHandle: String, sandboxID: String, port: Int) -> URL {
        portURL(serverURL: serverURL, accountHandle: accountHandle, sandboxID: sandboxID, port: port, action: "listen")
    }

    private static func portURL(
        serverURL: URL,
        accountHandle: String,
        sandboxID: String,
        port: Int,
        action: String,
        connection: String? = nil
    ) -> URL {
        var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "http" ? "ws" : "wss"
        components.path = components.path.trimmingSuffix("/")
            + "/api/accounts/\(accountHandle)/sandboxes/\(sandboxID)/ports/\(port)/\(action)"
        components.queryItems = connection.map { [URLQueryItem(name: "connection", value: $0)] }
        return components.url!
    }

    let url: URL
    /// A fresh bearer token for each connection, so a long forward outlives the token it started with.
    let token: @Sendable () async throws -> String
    var urlSession: URLSession = .shared
    var onNote: @Sendable (String) -> Void = { _ in }
    /// Carries connections as streams of one WebSocket; without it, or on a server without tunnels, each connection
    /// opens its own.
    var tunnel: SandboxPortTunnel?

    /// A tunnel through the WebSocket at `url` (`tunnelURL`), opened with this forward's token and session.
    func makeTunnel(_ url: URL) -> SandboxPortTunnel {
        let token = token
        let urlSession = urlSession
        return SandboxPortTunnel {
            let opened = try await SandboxWebSocket.open(
                url,
                authorization: "Bearer \(try await token())",
                urlSession: urlSession
            )
            return (opened.status, opened.socket, opened.headers["x-tuist-tunnel-features"]?.contains("early-data") == true)
        }
    }

    /// Binds 127.0.0.1:`port`, or a free port for 0, and returns the socket and the port it got.
    static func listen(port: Int) throws -> (socket: ForwardSocket, port: Int) {
        #if os(Windows)
            guard winsockStatus == 0 else { throw SandboxPortForwardError.listenFailed(port, reasonForError(winsockStatus)) }
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd != invalidSocket else { throw SandboxPortForwardError.listenFailed(port, reasonForError(socketError)) }
            var address = sockaddr_in()
            address.sin_family = ADDRESS_FAMILY(AF_INET)
            address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        #else
            #if canImport(Darwin) || canImport(Musl)
                let fd = socket(AF_INET, SOCK_STREAM, 0)
            #else
                let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
            #endif
            guard fd >= 0 else { throw SandboxPortForwardError.listenFailed(port, String(cString: strerror(errno))) }
            var reuse: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = in_addr_t(UInt32(0x7F00_0001).bigEndian)
        #endif
        address.sin_port = UInt16(port).bigEndian
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listenSocket(fd) == 0 else {
            let reason = reasonForError(socketError)
            closeSocket(fd)
            throw SandboxPortForwardError.listenFailed(port, reason)
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return (fd, Int(UInt16(bigEndian: address.sin_port)))
    }

    /// Accepts connections until the process ends.
    func serve(listener: ForwardSocket) async throws {
        #if !os(Windows)
            // Writing to a connection the local client closed must not end the process.
            signal(SIGPIPE, SIG_IGN)
        #endif
        // The first connection then costs about as much as later ones: from Sydney it took 3.8 s, most of it opening
        // the tunnel's WebSocket (2026-12-08).
        if let tunnel { Task { await tunnel.warm() } }
        while true {
            // errno is per thread, so it is read where accept ran.
            let (connection, error) = await Self.blocking { (accept(listener, nil, nil), socketError) }
            if connection == invalidSocket {
                #if os(Windows)
                    if error == WSAEINTR || error == WSAECONNABORTED { continue }
                #else
                    if error == EINTR || error == ECONNABORTED { continue }
                #endif
                throw SandboxPortForwardError.listenFailed(0, reasonForError(error))
            }
            Task { await forward(connection, through: url) }
        }
    }

    /// A reverse forward, like `ssh -R`: `url` is the sandbox port's listen URL, whose binary frames carry
    /// newline-delimited JSON (`TuistWeb.API.SandboxesController.listen_port`). Each connection a process in the
    /// sandbox makes is connected to `host`:`port` from this machine and claimed through `connectURL(id)`. The
    /// server ends a listen after an hour, and a deploy can drop it, so it listens again for up to `resumeWindow`;
    /// it stops when listening fails before it ever started.
    func serveReverse(
        connectURL: @escaping @Sendable (String) -> URL,
        host: String,
        port: Int,
        onListening: @escaping @Sendable () -> Void
    ) async throws {
        #if !os(Windows)
            signal(SIGPIPE, SIG_IGN)
        #endif
        var listened = false
        var droppedAt: Date?
        while true {
            let outcome = await listenOnce(connectURL: connectURL, host: host, port: port) {
                if !listened { onListening() }
                listened = true
            }
            switch outcome {
            case let .refused(reason):
                // After a drop, as on a server deploy, the server can answer 502 for a moment, and the sandbox keeps
                // the port for the old listen until it notices that listen ended.
                guard let since = droppedAt, Date().timeIntervalSince(since) < Self.resumeWindow else {
                    throw SandboxPortForwardError.reverseRefused(reason)
                }
            case let .ended(reachedListening):
                guard listened else { throw SandboxPortForwardError.reverseRefused("the server closed the forward") }
                if reachedListening || droppedAt == nil {
                    onNote("The reverse forward was interrupted; listening again.")
                    droppedAt = Date()
                } else if let since = droppedAt, Date().timeIntervalSince(since) >= Self.resumeWindow {
                    throw SandboxPortForwardError.reverseRefused("the server closed the forward")
                }
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private enum ListenOutcome {
        case refused(String)
        case ended(listening: Bool)
    }

    private struct ReverseEvent: Decodable {
        let type: String
        let id: String?
        let error: String?
    }

    private func listenOnce(
        connectURL: @escaping @Sendable (String) -> URL,
        host: String,
        port: Int,
        onListening: () -> Void
    ) async -> ListenOutcome {
        let opened: SandboxWebSocket.Opened
        do {
            opened = try await open(url)
        } catch {
            return .refused(error.localizedDescription)
        }
        guard let socket = opened.socket else {
            guard let status = opened.status else { return .ended(listening: false) }
            return .refused("HTTP \(status). Run `tuist sandbox show` to check the sandbox.")
        }
        defer { socket.close() }
        var buffer = Data()
        var listening = false
        do {
            while true {
                let data = try await socket.receive()
                buffer.append(data)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex ..< newline]
                    buffer = Data(buffer[buffer.index(after: newline)...])
                    guard let event = try? JSONDecoder().decode(ReverseEvent.self, from: line) else { continue }
                    switch event.type {
                    case "listening":
                        listening = true
                        onListening()
                    case "connection":
                        guard let id = event.id else { continue }
                        let claim = connectURL(id)
                        Task { await reverseConnection(claim, host: host, port: port) }
                    case "error":
                        return .refused(event.error ?? "the sandbox refused the port")
                    default:
                        continue
                    }
                }
            }
        } catch {
            return .ended(listening: listening)
        }
    }

    /// Connects one connection the sandbox announced to its target and claims it. When the target is unreachable,
    /// the claim still goes through and closes at once, so the process in the sandbox fails fast.
    private func reverseConnection(_ claim: URL, host: String, port: Int) async {
        let target: ForwardSocket
        do {
            target = try await Self.blocking { Result { try Self.dial(host: host, port: port) } }.get()
        } catch {
            onNote("Could not forward a connection from the sandbox: \(error.localizedDescription)")
            (try? await open(claim))?.socket?.close()
            return
        }
        await forward(target, through: claim)
    }

    /// Opens a TCP connection to `host`:`port`, trying each address the name resolves to.
    static func dial(host: String, port: Int) throws -> ForwardSocket {
        #if os(Windows)
            guard winsockStatus == 0 else { throw SandboxPortForwardError.dialFailed(host, port, reasonForError(winsockStatus)) }
            var hints = ADDRINFOW()
            hints.ai_socktype = SOCK_STREAM
            var result: UnsafeMutablePointer<ADDRINFOW>?
            let status = host.withCString(encodedAs: UTF16.self) { name in
                String(port).withCString(encodedAs: UTF16.self) { GetAddrInfoW(name, $0, &hints, &result) }
            }
            guard status == 0, let first = result else {
                throw SandboxPortForwardError.dialFailed(host, port, reasonForError(status))
            }
            defer { FreeAddrInfoW(first) }
        #else
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            #if canImport(Darwin) || canImport(Musl)
                hints.ai_socktype = SOCK_STREAM
            #else
                hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
            #endif
            var result: UnsafeMutablePointer<addrinfo>?
            let status = getaddrinfo(host, String(port), &hints, &result)
            guard status == 0, let first = result else {
                throw SandboxPortForwardError.dialFailed(host, port, String(cString: gai_strerror(status)))
            }
            defer { freeaddrinfo(first) }
        #endif
        var lastError: Int32 = 0
        var info = result
        while let current = info {
            let fd = socket(current.pointee.ai_family, current.pointee.ai_socktype, current.pointee.ai_protocol)
            if fd != invalidSocket {
                if connectSocket(fd, current.pointee.ai_addr, socklen_t(current.pointee.ai_addrlen)) == 0 { return fd }
                lastError = socketError
                closeSocket(fd)
            } else {
                lastError = socketError
            }
            info = current.pointee.ai_next
        }
        throw SandboxPortForwardError.dialFailed(host, port, reasonForError(lastError))
    }

    private func open(_ url: URL) async throws -> SandboxWebSocket.Opened {
        try await SandboxWebSocket.open(url, authorization: "Bearer \(try await token())", urlSession: urlSession)
    }

    /// The next bytes the local client sent, nil at its end of stream or an error.
    private static func readChunk(_ connection: ForwardSocket) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            #if os(Windows)
                let count = buffer.withUnsafeMutableBytes {
                    Int(recv(connection, $0.bindMemory(to: CChar.self).baseAddress, Int32($0.count), 0))
                }
            #else
                let count = buffer.withUnsafeMutableBytes { read(connection, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR { continue }
            #endif
            return count > 0 ? Data(buffer[0 ..< count]) : nil
        }
    }

    private static func writeAll(_ data: Data, to connection: ForwardSocket) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                #if os(Windows)
                    let start = bytes.bindMemory(to: CChar.self).baseAddress! + offset
                    let written = Int(send(connection, start, Int32(bytes.count - offset), 0))
                #else
                    let written = write(connection, bytes.baseAddress! + offset, bytes.count - offset)
                    if written < 0, errno == EINTR { continue }
                #endif
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }

    /// Runs a blocking system call off the cooperative thread pool. Each call gets its own serial queue, which
    /// libdispatch runs on its overcommit pool: that pool starts a thread whenever none is free. The global queue, and
    /// a private concurrent queue, share one worker per core with Swift's executor on Linux, so on a one-core machine a
    /// blocked `accept` held up the tasks that carry each connection (2026-12-10).
    private static func blocking<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue(label: "dev.tuist.sandbox-port-forward.blocking").async { continuation.resume(returning: body()) }
        }
    }
}

/// Resumable forwarding: one local connection over the WebSockets that carry it in turn.
extension SandboxPortForward {
    /// How long a forward keeps trying to carry its connection on a new WebSocket after one dropped; the host keeps
    /// the session about a minute.
    static let resumeWindow: TimeInterval = 55

    /// Local bytes go out in records of at most `sendChunk`, at most `sendWindow` ahead of what the sandbox
    /// acknowledged.
    static let sendChunk = SandboxForwardRecord.maxPayload
    static let sendWindow = SandboxForwardSession.bufferLimit

    /// Forwards `connection` through the WebSocket at `url`. It asks for a resumable session: when the host has one
    /// (the 101's `x-tuist-port-session`), the WebSocket carries records and one that drops, as on a server deploy, is
    /// replaced within `resumeWindow` without losing or repeating a byte. A host that predates sessions carries raw
    /// bytes, which a dropped WebSocket ends.
    func forward(_ connection: ForwardSocket, through url: URL) async {
        let session = SandboxForwardSession()
        // Local to sandbox: the bytes wait in the session until the sandbox acknowledges them.
        let reader = Task {
            while let data = await Self.blocking({ Self.readChunk(connection) }) {
                await session.append(data)
            }
            session.endLocal()
        }
        var target = Self.url(url, session: "new")
        var sessionID: String?
        var droppedAt: Date?
        attaching: while true {
            switch await attach(target, connection: connection, session: session, resuming: sessionID) {
            case .ended, .reopen:
                break attaching
            case let .refused(status):
                guard let since = droppedAt else {
                    let reason = status.map { " with HTTP \($0)" } ?? ""
                    onNote("The server refused the forward\(reason). Run `tuist sandbox show` to check the sandbox.")
                    break attaching
                }
                // A deploy answers 502 or 503 for a moment, or nothing at all; a 404 means the session is gone.
                guard status.map({ $0 >= 500 }) ?? true, Date().timeIntervalSince(since) < Self.resumeWindow else {
                    onNote("The forwarded connection could not be resumed.")
                    break attaching
                }
            case let .dropped(id, opened):
                guard let id else { break attaching }
                if opened || droppedAt == nil {
                    if droppedAt == nil { onNote("The forwarded connection was interrupted; resuming it.") }
                    droppedAt = Date()
                }
                sessionID = id
                target = Self.url(url, session: id)
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        session.close()
        #if os(Windows)
            shutdown(connection, SD_BOTH)
        #else
            shutdown(connection, Int32(SHUT_RDWR))
        #endif
        await reader.value
        closeSocket(connection)
    }

    private enum Attachment {
        /// The connection is over.
        case ended
        /// The WebSocket dropped after it opened (or, for `opened` false, while resuming), and the session, when
        /// there is one, can resume on another.
        case dropped(session: String?, opened: Bool)
        /// The WebSocket did not open, with its HTTP status when there was one.
        case refused(Int?)
        /// An early stream never reached the host (its tunnel expired, or the host has no sessions): open it again.
        case reopen
    }

    /// `url` with `session` in its query, keeping a reverse forward's `connection`.
    static func url(_ url: URL, session: String) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []).filter { $0.name != "session" }
            + [URLQueryItem(name: "session", value: session)]
        return components.url!
    }

    /// Carries the connection over one WebSocket until it ends or drops.
    private func attach(
        _ url: URL,
        connection: ForwardSocket,
        session: SandboxForwardSession,
        resuming: String?
    ) async -> Attachment {
        var channel: (task: SandboxForwardChannel, session: String?, early: SandboxPortTunnelAnswer?)?
        if let tunnel {
            // A new session's first bytes go out with its open, before the server answered.
            switch await tunnel.open(url, early: resuming == nil) {
            case let .stream(stream, session):
                channel = (stream, session, nil)
            case let .early(stream, answer):
                channel = (stream, nil, answer)
            case let .refused(status):
                return .refused(status)
            case let .failed(error):
                onNote("Could not forward a connection: \(error.localizedDescription)")
                return .ended
            case .unsupported:
                break
            }
        }
        if channel == nil {
            let opened: SandboxWebSocket.Opened
            do {
                opened = try await open(url)
            } catch {
                onNote("Could not forward a connection: \(error.localizedDescription)")
                return .ended
            }
            guard let socket = opened.socket else { return .refused(opened.status) }
            // The 101 names the session.
            channel = (socket, opened.headers["x-tuist-port-session"], nil)
        }
        guard let (task, hostSession, early) = channel else { return .ended }
        let outcome: Attachment
        if hostSession != nil || early != nil {
            outcome = await carry(task, connection: connection, session: session, sessionID: hostSession, early: early)
        } else {
            // A host or server without sessions.
            outcome = resuming == nil ? await raw(task, connection: connection, session: session) : .ended
        }
        task.close()
        if case .reopen = outcome {
            return await attach(url, connection: connection, session: session, resuming: resuming)
        }
        return outcome
    }

    /// A forward without a session: raw bytes both ways, as before sessions.
    private func raw(
        _ task: SandboxForwardChannel,
        connection: ForwardSocket,
        session: SandboxForwardSession
    ) async -> Attachment {
        let stopped = SandboxForwardFlag()
        let upload = Task {
            var offset: UInt64 = 0
            while let next = await session.next(from: offset, limit: 65536, stop: { stopped.isSet }) {
                if !next.data.isEmpty {
                    do { try await task.send(next.data) } catch { break }
                    offset = next.offset + UInt64(next.data.count)
                    session.acknowledge(offset)
                }
                if next.ended { break }
            }
            task.close()
        }
        while let data = try? await task.receive() {
            guard Self.writeAll(data, to: connection) else { break }
        }
        stopped.set()
        session.poke()
        await upload.value
        return .ended
    }

    /// A session's records over one WebSocket. With `early`, the stream opened without waiting for the server, and
    /// the local bytes follow the resume record at once instead of after the sandbox's: a new session's bytes start
    /// from 0 on both sides, so the request reaches the sandbox one round trip sooner.
    private func carry(
        _ task: SandboxForwardChannel,
        connection: ForwardSocket,
        session: SandboxForwardSession,
        sessionID: String?,
        early: SandboxPortTunnelAnswer? = nil
    ) async -> Attachment {
        typealias Record = SandboxForwardRecord
        let stopped = SandboxForwardFlag()
        func upload(from offset: UInt64) -> Task<Void, Never> {
            Task {
                var offset = offset
                while let next = await session.next(
                    from: offset,
                    limit: Self.sendChunk,
                    window: Self.sendWindow,
                    stop: { stopped.isSet }
                ) {
                    do {
                        if !next.data.isEmpty { try await task.send(Record.encode(Record.data, next.data)) }
                        if next.ended {
                            try await task.send(Record.encode(Record.fin))
                            return
                        }
                    } catch {
                        // A send that failed may have left part of a record on the WebSocket; the session resumes on
                        // another.
                        task.close()
                        return
                    }
                    offset = next.offset + UInt64(next.data.count)
                }
            }
        }
        var uploading: Task<Void, Never>?
        var outcome: Attachment?
        var parser = Record.Parser()
        var resumed = true
        do {
            try await task.send(Record.encode(Record.resume, count: session.receivedCount))
            if early != nil { uploading = upload(from: 0) }
        } catch {
            task.close()
            resumed = false
        }
        receiving: while resumed {
            guard let data = try? await task.receive() else { break }
            parser.append(data)
            do {
                while let (kind, payload) = try parser.next() {
                    switch kind {
                    case Record.resume:
                        // The sandbox received the local bytes before this offset.
                        guard uploading == nil, let offset = Record.count(payload) else { continue }
                        session.acknowledge(offset)
                        uploading = upload(from: offset)
                    case Record.data:
                        guard Self.writeAll(payload, to: connection) else {
                            // The local client went away: ending the sandbox's side ends the connection.
                            try? await task.send(Record.encode(Record.fin))
                            outcome = .ended
                            break receiving
                        }
                        session.didReceive(payload.count)
                        do {
                            try await task.send(Record.encode(Record.ack, count: session.receivedCount))
                        } catch {
                            break receiving
                        }
                    case Record.ack:
                        if let offset = Record.count(payload) { session.acknowledge(offset) }
                    case Record.fin:
                        outcome = .ended
                        break receiving
                    default:
                        outcome = .ended
                        break receiving
                    }
                }
            } catch {
                outcome = .ended
                break
            }
        }
        stopped.set()
        session.poke()
        await uploading?.value
        var sessionID = sessionID
        if let early {
            // The stream ended, so the answer came, or the tunnel or the stream ended without one.
            task.close()
            switch await early.value {
            case let .opened(session):
                sessionID = session
            case let .refused(_, code) where code == "sessions_unsupported":
                // The server dropped the early bytes; the session still holds them all.
                await tunnel?.refuseEarlyData()
                return .reopen
            case let .refused(status, _):
                return .refused(status)
            case .expired:
                return .reopen
            case .dropped:
                // The bytes may have reached the sandbox, and without the session's ID nothing can resume it.
                return .ended
            }
        }
        // The connection is over only once the sandbox's stream ended: after the local stream's end, the sandbox's
        // bytes still come, and a dropped WebSocket resumes for them.
        return outcome ?? .dropped(session: sessionID, opened: true)
    }
}

/// `listen(2)`, which `SandboxPortForward.listen(port:)` shadows inside the type.
private func listenSocket(_ fd: ForwardSocket) -> Int32 {
    listen(fd, 128)
}

/// `connect(2)`, named apart so nothing inside the type can shadow it.
private func connectSocket(_ fd: ForwardSocket, _ address: UnsafePointer<sockaddr>!, _ length: socklen_t) -> Int32 {
    connect(fd, address, length)
}

extension String {
    fileprivate func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}
