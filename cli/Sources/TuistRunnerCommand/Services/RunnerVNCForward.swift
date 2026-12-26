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

    typealias ViewerSocket = SOCKET
    private let invalidSocket = INVALID_SOCKET
    private let winsockStatus: Int32 = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data)
    }()

    private var socketError: Int32 { WSAGetLastError() }
    private func reasonForError(_ error: Int32) -> String { "Winsock error \(error)" }
#else
    typealias ViewerSocket = Int32
    private let invalidSocket: ViewerSocket = -1
    private var socketError: Int32 { errno }
    private func reasonForError(_ error: Int32) -> String { String(cString: strerror(error)) }
#endif

/// A connection the local VNC viewer opened to 127.0.0.1.
actor RunnerVNCSocketStream: RunnerVNCByteStream {
    let fd: ViewerSocket
    private var buffer = Data()

    init(fd: ViewerSocket) {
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
                #if !os(Windows)
                    if count < 0, errno == EINTR { continue }
                #endif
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
                    #if !os(Windows)
                        if written < 0, errno == EINTR { continue }
                    #endif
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

    static func listen(port: Int) throws -> (socket: ViewerSocket, port: Int) {
        #if os(Windows)
            guard winsockStatus == 0 else { throw RunnerVNCError.listenFailed(port, reasonForError(winsockStatus)) }
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd != invalidSocket else { throw RunnerVNCError.listenFailed(port, reasonForError(socketError)) }
            var address = sockaddr_in()
            address.sin_family = ADDRESS_FAMILY(AF_INET)
            address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        #else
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
            address.sin_addr.s_addr = in_addr_t(UInt32(0x7F00_0001).bigEndian)
        #endif
        address.sin_port = UInt16(port).bigEndian
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listenSocket(fd) == 0 else {
            let reason = reasonForError(socketError)
            closeSocket(fd)
            throw RunnerVNCError.listenFailed(port, reason)
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return (fd, Int(UInt16(bigEndian: address.sin_port)))
    }

    /// Accepts viewer connections until the process ends.
    func serve(listener: ViewerSocket) async throws {
        #if !os(Windows)
            signal(SIGPIPE, SIG_IGN)
        #endif
        while true {
            let (connection, error) = await Self.blocking { (accept(listener, nil, nil), socketError) }
            if connection == invalidSocket {
                #if os(Windows)
                    if error == WSAEINTR || error == WSAECONNABORTED { continue }
                #else
                    if error == EINTR || error == ECONNABORTED { continue }
                #endif
                throw RunnerVNCError.listenFailed(0, reasonForError(error))
            }
            Task { await forward(connection) }
        }
    }

    private func forward(_ connection: ViewerSocket) async {
        defer { closeSocket(connection) }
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
        #if os(Windows)
            shutdown(connection, SD_BOTH)
        #else
            shutdown(connection, Int32(SHUT_RDWR))
        #endif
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

private func listenSocket(_ fd: ViewerSocket) -> Int32 {
    listen(fd, 16)
}

private func closeSocket(_ fd: ViewerSocket) {
    #if os(Windows)
        closesocket(fd)
    #else
        close(fd)
    #endif
}

/// `read(2)` and `write(2)`, named apart so the stream types' own `read`/`write` cannot shadow them.
private func systemRead(_ fd: ViewerSocket, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
    #if os(Windows)
        Int(recv(fd, buffer?.assumingMemoryBound(to: CChar.self), Int32(count), 0))
    #else
        read(fd, buffer, count)
    #endif
}

private func systemWrite(_ fd: ViewerSocket, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
    #if os(Windows)
        Int(send(fd, buffer.assumingMemoryBound(to: CChar.self), Int32(count), 0))
    #else
        write(fd, buffer, count)
    #endif
}
