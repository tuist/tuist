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

/// A connection the local VNC viewer opened to 127.0.0.1.
actor RunnerVNCSocketStream: RunnerVNCByteStream {
    let fd: Int32
    private var buffer = Data()

    init(fd: Int32) {
        self.fd = fd
    }

    func read(_ count: Int) async throws -> Data {
        var received = buffer
        buffer = Data()
        while received.count < count {
            guard let chunk = await nextChunk() else { throw RunnerVNCError.closed }
            received.append(chunk)
        }
        let result = received.prefix(count)
        buffer = Data(received.dropFirst(count))
        return Data(result)
    }

    /// Bytes already buffered during the handshake, then whatever the viewer sends next; nil at its end of stream.
    func nextChunk() async -> Data? {
        if !buffer.isEmpty {
            defer { buffer = Data() }
            return buffer
        }
        let fd = fd
        return await RunnerVNCForward.blocking {
            var bytes = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = bytes.withUnsafeMutableBytes { systemRead(fd, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR { continue }
                return count > 0 ? Data(bytes[0 ..< count]) : nil
            }
        }
    }

    func write(_ data: Data) async throws {
        let fd = fd
        let written = await RunnerVNCForward.blocking {
            data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let written = systemWrite(fd, bytes.baseAddress! + offset, bytes.count - offset)
                    if written < 0, errno == EINTR { continue }
                    guard written > 0 else { return false }
                    offset += written
                }
                return true
            }
        }
        guard written else { throw RunnerVNCError.closed }
    }
}

/// The runner's relay, reached through the server's WebSocket, whose binary frames carry the VNC connection's bytes.
actor RunnerVNCWebSocketStream: RunnerVNCByteStream {
    let task: URLSessionWebSocketTask
    private var buffer = Data()

    init(task: URLSessionWebSocketTask, received: Data = Data()) {
        self.task = task
        buffer = received
    }

    func read(_ count: Int) async throws -> Data {
        var received = buffer
        buffer = Data()
        while received.count < count {
            guard let chunk = try await nextChunk() else { throw RunnerVNCError.closed }
            received.append(chunk)
        }
        let result = received.prefix(count)
        buffer = Data(received.dropFirst(count))
        return Data(result)
    }

    func nextChunk() async throws -> Data? {
        if !buffer.isEmpty {
            defer { buffer = Data() }
            return buffer
        }
        while true {
            switch try await task.receive() {
            case let .data(data): return data
            case .string: continue
            @unknown default: continue
            }
        }
    }

    func write(_ data: Data) async throws {
        try await task.send(.data(data))
    }
}

/// Serves the runner's screen on 127.0.0.1 for a local VNC viewer. Each connection the viewer opens asks the server
/// for a VNC session (the server reuses the job's open one), waits for the runner's host to open its relay, bridges
/// the handshake (`RunnerVNCHandshake`) and then copies bytes both ways until either side closes.
struct RunnerVNCForward {
    let session: @Sendable () async throws -> RunnerShellSession
    let token: @Sendable () async throws -> String
    let password: String
    var urlSession: URLSession = .shared
    var onNote: @Sendable (String) -> Void = { _ in }
    /// How long to wait for the host to open the relay; it usually takes a few seconds.
    var relayTimeout: TimeInterval = 60

    static func listen(port: Int) throws -> (socket: Int32, port: Int) {
        #if canImport(Darwin) || canImport(Musl)
            let fd = socket(AF_INET, SOCK_STREAM, 0)
        #else
            let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard fd >= 0 else { throw RunnerVNCError.listenFailed(port, String(cString: strerror(errno))) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = in_addr_t(UInt32(0x7F00_0001).bigEndian)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listenSocket(fd) == 0 else {
            let reason = String(cString: strerror(errno))
            close(fd)
            throw RunnerVNCError.listenFailed(port, reason)
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return (fd, Int(UInt16(bigEndian: address.sin_port)))
    }

    /// Accepts viewer connections until the process ends.
    func serve(listener: Int32) async throws {
        signal(SIGPIPE, SIG_IGN)
        while true {
            let (connection, error) = await Self.blocking { (accept(listener, nil, nil), errno) }
            if connection < 0 {
                if error == EINTR || error == ECONNABORTED { continue }
                throw RunnerVNCError.listenFailed(0, String(cString: strerror(error)))
            }
            Task { await forward(connection) }
        }
    }

    private func forward(_ connection: Int32) async {
        defer { close(connection) }
        let task: URLSessionWebSocketTask
        let received: Data
        do {
            (task, received) = try await connectRelay()
        } catch {
            onNote(error.localizedDescription)
            return
        }
        defer { task.cancel(with: .normalClosure, reason: nil) }
        let viewer = RunnerVNCSocketStream(fd: connection)
        let relay = RunnerVNCWebSocketStream(task: task, received: received)
        do {
            try await RunnerVNCHandshake.bridge(viewer: viewer, relay: relay, password: password)
        } catch {
            onNote(error.localizedDescription)
            return
        }
        let upload = Task {
            while let data = await viewer.nextChunk() {
                do { try await relay.write(data) } catch { break }
            }
            task.cancel(with: .normalClosure, reason: nil)
        }
        while let data = try? await relay.nextChunk() {
            do { try await viewer.write(data) } catch { break }
        }
        task.cancel(with: .normalClosure, reason: nil)
        shutdown(connection, Int32(SHUT_RDWR))
        await upload.value
    }

    /// Opens the WebSocket to the relay, asking again while the server answers 425 because the host has not opened
    /// the relay yet. Returns the relay's first bytes with the task.
    private func connectRelay() async throws -> (URLSessionWebSocketTask, Data) {
        let session = try await session()
        let deadline = Date().addingTimeInterval(relayTimeout)
        while true {
            var request = URLRequest(url: session.websocketURL)
            request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
            request.setValue(session.websocketProtocol, forHTTPHeaderField: "x-tuist-runner-vnc-token")
            let task = urlSession.webSocketTask(with: request)
            task.resume()
            // The relay speaks first (its RFB version), so the first message arrives once the upgrade succeeded and a
            // refusal such as 425 fails it. A ping would not do: URLSession only reports pongs to a pending receive.
            do {
                if case let .data(data) = try await task.receive() { return (task, data) }
                return (task, Data())
            } catch {}
            let status = (task.response as? HTTPURLResponse)?.statusCode
            task.cancel(with: .normalClosure, reason: nil)
            guard status == 425, Date() < deadline else { throw RunnerVNCError.relayUnavailable }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    static func blocking<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: body()) }
        }
    }
}

private func listenSocket(_ fd: Int32) -> Int32 {
    listen(fd, 16)
}

/// `read(2)` and `write(2)`, named apart so the stream types' own `read`/`write` cannot shadow them.
private func systemRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
    read(fd, buffer, count)
}

private func systemWrite(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
    write(fd, buffer, count)
}
