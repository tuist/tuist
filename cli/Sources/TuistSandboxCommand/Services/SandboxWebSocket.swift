import Foundation

#if canImport(FoundationNetworking)
    import Crypto
    import FoundationNetworking
    import NIOCore
    import NIOPosix
    import NIOSSL
    import NIOWebSocket
    import TuistEnvironment
    import TuistHTTP
#endif

/// One WebSocket of a port forward, carrying binary messages. On macOS it is a `URLSessionWebSocketTask`. On Linux,
/// FoundationNetworking's WebSocket spins a core per open socket on libcurl's write readiness and fails sends once
/// libcurl buffers 64 KiB, which held a reverse forward to about 1 MB/s (2026-12-03), so it is a SwiftNIO client that
/// honors the CLI's environment proxy (CONNECT, with `NO_PROXY`) and CA certificate as `URLSession.tuistShared` does.
final class SandboxWebSocket: @unchecked Sendable {
    /// The handshake's answer: its HTTP status (nil when there was none) and the socket, only for a 101.
    struct Opened {
        let status: Int?
        let headers: [String: String]
        let socket: SandboxWebSocket?
    }

    struct Closed: Error {}

    #if canImport(FoundationNetworking)
        private let channel: Channel
        private let messages: AsyncThrowingStream<Data, Error>
        private var iterator: AsyncThrowingStream<Data, Error>.AsyncIterator

        private init(channel: Channel, messages: AsyncThrowingStream<Data, Error>) {
            self.channel = channel
            self.messages = messages
            iterator = messages.makeAsyncIterator()
        }

        /// Opens a WebSocket to `url` with the `Authorization` value `authorization`. A connection that fails answers
        /// no status, as a deploy can; only a proxy setting no request can use throws.
        static func open(_ url: URL, authorization: String, urlSession _: URLSession) async throws -> Opened {
            do {
                return try await NIOWebSocketClient.open(url, authorization: authorization)
            } catch let error as EnvironmentProxy.Unsupported {
                throw error
            } catch {
                return Opened(status: nil, headers: [:], socket: nil)
            }
        }

        func send(_ data: Data) async throws {
            let frame = WebSocketFrame(
                fin: true,
                opcode: .binary,
                maskKey: .random(),
                data: channel.allocator.buffer(bytes: data)
            )
            try await channel.writeAndFlush(frame)
        }

        /// The next binary message; throws once the WebSocket is closed.
        func receive() async throws -> Data {
            guard let message = try await iterator.next() else { throw Closed() }
            return message
        }

        func close() {
            channel.close(promise: nil)
        }

        fileprivate static func make(channel: Channel, messages: AsyncThrowingStream<Data, Error>) -> SandboxWebSocket {
            SandboxWebSocket(channel: channel, messages: messages)
        }
    #else
        private let task: URLSessionWebSocketTask

        private init(task: URLSessionWebSocketTask) {
            self.task = task
        }

        static func open(_ url: URL, authorization: String, urlSession: URLSession) async throws -> Opened {
            var request = URLRequest(url: url)
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
            let task = urlSession.webSocketTask(with: request)
            task.resume()
            // The 101 is awaited rather than pinged for, so its headers are read once it arrived.
            let deadline = Date().addingTimeInterval(30)
            while task.response == nil, task.state == .running, Date() < deadline {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            let response = task.response as? HTTPURLResponse
            guard response?.statusCode == 101 else {
                task.cancel(with: .normalClosure, reason: nil)
                return Opened(status: response?.statusCode, headers: [:], socket: nil)
            }
            var headers: [String: String] = [:]
            for case let (name as String, value as String) in response?.allHeaderFields ?? [:] {
                headers[name.lowercased()] = value
            }
            return Opened(status: 101, headers: headers, socket: SandboxWebSocket(task: task))
        }

        func send(_ data: Data) async throws {
            try await task.send(.data(data))
        }

        func receive() async throws -> Data {
            while true {
                if case let .data(data) = try await task.receive() { return data }
            }
        }

        func close() {
            task.cancel(with: .normalClosure, reason: nil)
        }
    #endif
}

#if canImport(FoundationNetworking)
    enum SandboxWebSocketError: Error {
        case invalidURL
        case proxyRefused
        case invalidHandshake
    }

    /// The SwiftNIO side of `SandboxWebSocket`: TCP, then a proxy's CONNECT, then TLS, then the HTTP/1.1 upgrade,
    /// each set up before the next, so nothing is written before the step it needs has finished.
    enum NIOWebSocketClient {
        static func open(
            _ url: URL,
            authorization: String,
            variables: [String: String] = Environment.current.variables
        ) async throws -> SandboxWebSocket.Opened {
            guard let host = url.host, let scheme = url.scheme, ["ws", "wss"].contains(scheme) else {
                throw SandboxWebSocketError.invalidURL
            }
            let secure = scheme == "wss"
            let port = url.port ?? (secure ? 443 : 80)
            let authority = url.port.map { "\(host):\($0)" } ?? host
            let proxy = try EnvironmentProxy.url(
                host: host,
                authority: authority,
                secure: secure,
                variables: variables,
                enabled: HTTPSettings.current.useEnvironmentProxy
            )
            let tls = try sslContext(variables: variables)

            let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .connectTimeout(.seconds(30))
                .connect(
                    host: proxy?.host ?? host,
                    port: proxy?.port ?? (proxy == nil ? port : proxy?.scheme == "https" ? 443 : 80)
                ).get()
            do {
                if let proxy {
                    if proxy.scheme == "https", let proxyHost = proxy.host {
                        try await addTLS(channel, context: tls, hostname: proxyHost)
                    }
                    var request = "CONNECT \(host):\(port) HTTP/1.1\r\nHost: \(host):\(port)\r\n"
                    if let user = proxy.user {
                        let credential = Data("\(user):\(proxy.password ?? "")".utf8).base64EncodedString()
                        request += "Proxy-Authorization: Basic \(credential)\r\n"
                    }
                    let (status, _) = try await exchange(channel, request: request + "\r\n")
                    guard status == 200 else { throw SandboxWebSocketError.proxyRefused }
                }
                if secure { try await addTLS(channel, context: tls, hostname: host) }

                let key = Data((0 ..< 16).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
                var target = url.path.isEmpty ? "/" : url.path
                if let query = url.query { target += "?\(query)" }
                let request = "GET \(target) HTTP/1.1\r\nHost: \(authority)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                    + "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\nAuthorization: \(authorization)\r\n"
                    + "User-Agent: tuist\r\n\r\n"
                let (status, headers) = try await exchange(channel, request: request)
                guard status == 101 else {
                    channel.close(promise: nil)
                    return .init(status: status, headers: headers, socket: nil)
                }
                let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
                guard headers["sec-websocket-accept"] == Data(digest).base64EncodedString() else {
                    throw SandboxWebSocketError.invalidHandshake
                }
                let messages = try await channel.eventLoop.submit {
                    let (messages, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
                    let pipeline = channel.pipeline.syncOperations
                    try pipeline.addHandler(WebSocketFrameEncoder())
                    // Records reach 64 KiB, beyond the decoder's 16 KiB default.
                    try pipeline.addHandler(ByteToMessageHandler(WebSocketFrameDecoder(maxFrameSize: 1 << 20)))
                    try pipeline.addHandler(NIOWebSocketFrameAggregator(
                        minNonFinalFragmentSize: 0,
                        maxAccumulatedFrameCount: 1024,
                        maxAccumulatedFrameSize: 1 << 20
                    ))
                    try pipeline.addHandler(MessageHandler(continuation: continuation))
                    // Bytes that came after the 101 now reach the decoder.
                    try pipeline.removeHandler(pipeline.handler(type: HeadReader.self))
                    return messages
                }.get()
                return .init(status: 101, headers: headers, socket: .make(channel: channel, messages: messages))
            } catch {
                channel.close(promise: nil)
                throw error
            }
        }

        private static func addTLS(_ channel: Channel, context: NIOSSLContext, hostname: String) async throws {
            try await channel.eventLoop.submit {
                // TLS sits below anything reading the proxy's reply, which has nothing more to pass on.
                let pipeline = channel.pipeline.syncOperations
                if let reader = try? pipeline.handler(type: HeadReader.self) { try pipeline.removeHandler(reader) }
                // As TuistREAPI's makeTLSHandler does off Apple platforms: full verification, then the key deny.
                let handler = try NIOSSLClientHandler(
                    context: context,
                    serverHostname: hostname,
                    verificationCallback: { result, certificate in
                        guard case .certificateVerified = result, let bytes = try? certificate.toDERBytes(),
                              CertificateTrust.isAllowed(derCertificate: Data(bytes))
                        else { return .failed }
                        return .certificateVerified
                    }
                )
                try pipeline.addHandler(handler)
            }.get()
        }

        /// Writes `request` and reads the response's head; a reader stays in the pipeline holding what came after it.
        private static func exchange(_ channel: Channel, request: String) async throws -> (Int, [String: String]) {
            let head = channel.eventLoop.makePromise(of: String.self)
            try await channel.eventLoop.submit {
                let pipeline = channel.pipeline.syncOperations
                if let previous = try? pipeline.handler(type: HeadReader.self) {
                    try pipeline.removeHandler(previous)
                }
                try pipeline.addHandler(HeadReader(promise: head))
                channel.writeAndFlush(channel.allocator.buffer(string: request), promise: nil)
            }.get()
            // Closing fails the head through the reader, which completes it only once.
            let scheduled = channel.eventLoop.scheduleTask(in: .seconds(30)) { channel.close(promise: nil) }
            defer { scheduled.cancel() }
            let text = try await head.futureResult.get()
            let lines = text.components(separatedBy: "\r\n")
            let statusLine = lines.first?.split(separator: " ") ?? []
            guard statusLine.count >= 2, statusLine[0].hasPrefix("HTTP/1."), let status = Int(statusLine[1]) else {
                throw SandboxWebSocketError.invalidHandshake
            }
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            return (status, headers)
        }

        private static let contextsLock = NSLock()
        private nonisolated(unsafe) static var contexts: [String: NIOSSLContext] = [:]

        /// One context per CA certificate setting for the process: making one loads and parses the system's trust
        /// roots, which took about a second per WebSocket on a one-core Linux VM (2026-12-08).
        private static func sslContext(variables: [String: String]) throws -> NIOSSLContext {
            let key = caCertificatePath(variables: variables) ?? ""
            if let context = contextsLock.withLock({ contexts[key] }) { return context }
            let context = try NIOSSLContext(configuration: tlsConfiguration(variables: variables))
            contextsLock.withLock { contexts[key] = context }
            return context
        }

        private static func caCertificatePath(variables: [String: String]) -> String? {
            variables["TUIST_CA_CERTIFICATE"].flatMap { $0.isEmpty ? nil : $0 } ?? HTTPSettings.current.caCertificatePath
        }

        private static func tlsConfiguration(variables: [String: String]) throws -> TLSConfiguration {
            var tls = TLSConfiguration.makeClientConfiguration()
            tls.applicationProtocols = ["http/1.1"]
            if let path = caCertificatePath(variables: variables) {
                let bytes = Array(try Data(contentsOf: URL(fileURLWithPath: path)))
                let certificates = (try? NIOSSLCertificate.fromPEMBytes(bytes)) ?? []
                tls.additionalTrustRoots = [.certificates(
                    try certificates.isEmpty ? [NIOSSLCertificate(bytes: bytes, format: .der)] : certificates
                )]
            }
            return tls
        }
    }

    /// Reads one HTTP response head, then holds the bytes after it until it is removed, when it passes them on.
    private final class HeadReader: ChannelInboundHandler, RemovableChannelHandler {
        typealias InboundIn = ByteBuffer
        typealias InboundOut = ByteBuffer

        private let promise: EventLoopPromise<String>
        private var buffer = ByteBuffer()
        private var done = false

        init(promise: EventLoopPromise<String>) {
            self.promise = promise
        }

        func channelRead(context _: ChannelHandlerContext, data: NIOAny) {
            var bytes = unwrapInboundIn(data)
            buffer.writeBuffer(&bytes)
            guard !done else { return }
            let view = buffer.readableBytesView
            guard let end = view.firstRange(of: [0x0D, 0x0A, 0x0D, 0x0A]) else {
                if buffer.readableBytes > 16 << 10 { fail(SandboxWebSocketError.invalidHandshake) }
                return
            }
            let length = end.upperBound - view.startIndex
            let head = buffer.readString(length: length) ?? ""
            done = true
            promise.succeed(head)
        }

        func channelInactive(context: ChannelHandlerContext) {
            fail(SandboxWebSocket.Closed())
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            fail(error)
            context.fireErrorCaught(error)
        }

        func removeHandler(context: ChannelHandlerContext, removalToken: ChannelHandlerContext.RemovalToken) {
            if buffer.readableBytes > 0 { context.fireChannelRead(wrapInboundOut(buffer)) }
            buffer.clear()
            context.leavePipeline(removalToken: removalToken)
        }

        private func fail(_ error: Error) {
            guard !done else { return }
            done = true
            promise.fail(error)
        }
    }

    /// Hands binary messages to the socket's reader, answers pings, and ends the stream on a close.
    private final class MessageHandler: ChannelInboundHandler {
        typealias InboundIn = WebSocketFrame
        typealias OutboundOut = WebSocketFrame

        private let continuation: AsyncThrowingStream<Data, Error>.Continuation

        init(continuation: AsyncThrowingStream<Data, Error>.Continuation) {
            self.continuation = continuation
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let frame = unwrapInboundIn(data)
            switch frame.opcode {
            case .binary:
                var payload = frame.unmaskedData
                continuation.yield(Data(payload.readBytes(length: payload.readableBytes) ?? []))
            case .ping:
                let pong = WebSocketFrame(fin: true, opcode: .pong, maskKey: .random(), data: frame.unmaskedData)
                context.writeAndFlush(wrapOutboundOut(pong), promise: nil)
            case .connectionClose:
                continuation.finish()
                let close = WebSocketFrame(
                    fin: true,
                    opcode: .connectionClose,
                    maskKey: .random(),
                    data: context.channel.allocator.buffer(capacity: 0)
                )
                context.writeAndFlush(wrapOutboundOut(close)).whenComplete { _ in context.close(promise: nil) }
            default:
                break
            }
        }

        func channelInactive(context: ChannelHandlerContext) {
            continuation.finish()
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            continuation.finish(throwing: error)
            context.close(promise: nil)
        }
    }
#endif
