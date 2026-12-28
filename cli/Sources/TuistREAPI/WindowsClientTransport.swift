#if os(Windows)
    import CTuistREAPI
    import Dispatch
    import Foundation
    import GRPCCore
    import Synchronization
    import TuistHTTP

    /// curl owns the HTTP/2 connection and TLS session. GRPCCore still owns serialization,
    /// deadlines and the generated unary, client-streaming and server-streaming clients.
    final class WindowsClientTransport: ClientTransport {
        typealias Bytes = [UInt8]
        private static let available = tuist_curl_init()
        private let shutdown = AsyncStream<Void>.makeStream()
        private let idle = Mutex<Connection?>(nil)
        private let endpoint: GRPCEndpoint
        private let proxy: String
        private let roots: Data?
        fileprivate let blockedHashes: Set<String>

        init(endpoint: GRPCEndpoint, proxy: URL?, roots: Data?, blockedHashes: Set<String>) {
            self.endpoint = endpoint
            self.proxy = proxy?.absoluteString ?? ""
            self.roots = roots
            self.blockedHashes = blockedHashes
        }

        var retryThrottle: RetryThrottle? { nil }
        func config(forMethod _: MethodDescriptor) -> MethodConfig? { nil }

        func connect() async throws {
            for await _ in shutdown.stream {}
        }

        func beginGracefulShutdown() {
            shutdown.continuation.finish()
        }

        func withStream<T: Sendable>(
            descriptor: MethodDescriptor,
            options: CallOptions,
            _ closure: (RPCStream<Inbound, Outbound>, ClientContext) async throws -> T
        ) async throws -> T {
            guard Self.available else {
                throw RPCError(code: .failedPrecondition, message: "Remote caching requires libcurl with HTTP/2 and OpenSSL.")
            }
            let context = ClientContext(descriptor: descriptor, remotePeer: endpoint.authority, localPeer: "")
            let call = WindowsCall(transport: self, descriptor: descriptor, options: options)
            let stream = RPCStream(descriptor: descriptor, inbound: call.inbound, outbound: Outbound(wrapping: call))
            return try await withTaskCancellationHandler {
                defer { call.cancel() }
                return try await closure(stream, context)
            } onCancel: {
                call.cancel()
            }
        }

        /// A handle is exclusively leased to one blocking worker until curl_easy_perform returns.
        private final class Connection: @unchecked Sendable {
            let handle: OpaquePointer

            init() throws {
                guard let handle = tuist_connection_create() else {
                    throw RPCError(code: .internalError, message: "Could not allocate a curl handle.")
                }
                self.handle = handle
            }

            deinit { tuist_connection_destroy(handle) }
        }

        fileprivate func perform(_ call: WindowsCall, metadata: Metadata) throws {
            let connection = try idle.withLock { idle in
                defer { idle = nil }
                return try idle ?? Connection()
            }
            let url = "\(endpoint.isTLS ? "https" : "http")://\(endpoint.authority)/\(call.descriptor.fullyQualifiedMethod)"
            var headers = ["content-type: application/grpc", "te: trailers", "expect:"]
            for (key, value) in metadata {
                headers.append("\(key): \(value.encoded())")
            }
            for header in headers {
                guard header.utf8.allSatisfy({ (32 ... 126).contains($0) }), tuist_add_header(connection.handle, header) else {
                    throw RPCError(code: .invalidArgument, message: "Invalid gRPC request metadata.")
                }
            }
            var timedOut = false
            let error = (roots ?? Data()).withUnsafeBytes { bytes in
                let callbacks = TuistCallbacks(
                    context: Unmanaged.passUnretained(call).toOpaque(),
                    roots: bytes.baseAddress,
                    rootsLength: bytes.count,
                    allowed: { context, bytes, length in
                        CertificateTrust.isAllowed(
                            derCertificate: Data(bytes: bytes!, count: Int(length)),
                            additionalBlockedSPKIHashes: WindowsCall.from(context).transport.blockedHashes
                        )
                    },
                    cancelled: { WindowsCall.from($0).cancelled },
                    read: { WindowsCall.from($0).read(into: $1!, count: $2) },
                    header: { WindowsCall.from($0).header(UnsafeBufferPointer(start: $1, count: $2)) },
                    body: { WindowsCall.from($0).body(UnsafeBufferPointer(start: $1, count: $2)) }
                )
                return tuist_perform(connection.handle, url, proxy, call.timeoutMS, callbacks, &timedOut)
            }
            if let error {
                throw RPCError(code: timedOut ? .deadlineExceeded : .unavailable, message: String(cString: error))
            }
            idle.withLock { if $0 == nil { $0 = connection } }
        }
    }

    /// Only the curl worker blocks. An upload write suspends until curl consumes its frame;
    /// the response callback waits for the consumer before yielding another message.
    private final class WindowsCall: ClosableRPCWriterProtocol, @unchecked Sendable {
        typealias Element = RPCRequestPart<[UInt8]>
        let transport: WindowsClientTransport
        let descriptor: MethodDescriptor
        let timeoutMS: Int32
        private let maxMessageBytes: Int
        private let responses = AsyncThrowingStream<RPCResponsePart<[UInt8]>, Error>.makeStream()
        private let consumed = DispatchSemaphore(value: 0)
        private let ready = DispatchSemaphore(value: 0)
        private let request = Mutex(Request())

        private struct Request {
            var frame = Data()
            var writer: CheckedContinuation<Void, Error>?
            var finished = false
            var cancelled = false
        }

        // Only touched by synchronous callbacks on the worker.
        private var buffer = Data()
        private var httpStatus = 0
        private var metadata = Metadata()
        private var sentMetadata = false
        private var status: Status.Code?
        private var message = ""
        private var grpcContent = false

        init(transport: WindowsClientTransport, descriptor: MethodDescriptor, options: CallOptions) {
            self.transport = transport
            self.descriptor = descriptor
            maxMessageBytes = options.maxResponseMessageBytes ?? 4 * 1024 * 1024
            timeoutMS = options.timeout.map { Int32(max(1, min(Double(Int32.max), $0 / .milliseconds(1)))) } ?? 0
        }

        static func from(_ context: UnsafeMutableRawPointer?) -> WindowsCall {
            Unmanaged<WindowsCall>.fromOpaque(context!).takeUnretainedValue()
        }

        var inbound: WindowsClientTransport.Inbound {
            .init(wrapping: responses.stream.map { [consumed] part in
                if case .message = part { consumed.signal() }
                return part
            })
        }

        var cancelled: Bool { request.withLock { $0.cancelled } }

        func write(_ element: Element) async throws {
            try Task.checkCancellation()
            switch element {
            case let .metadata(metadata):
                DispatchQueue.global().async { self.run(metadata) }
            case let .message(bytes):
                guard let size = UInt32(exactly: bytes.count) else {
                    throw RPCError(code: .resourceExhausted, message: "Request exceeds gRPC frame limit.")
                }
                try await withCheckedThrowingContinuation { (writer: CheckedContinuation<Void, Error>) in
                    request.withLock { request in
                        guard !request.cancelled, !request.finished, request.writer == nil else {
                            writer.resume(throwing: CancellationError())
                            return
                        }
                        request.frame = Data([0])
                        withUnsafeBytes(of: size.bigEndian) { request.frame.append(contentsOf: $0) }
                        request.frame.append(contentsOf: bytes)
                        request.writer = writer
                        ready.signal()
                    }
                }
            }
        }

        func write(contentsOf elements: some Sequence<Element>) async throws {
            for element in elements {
                try await write(element)
            }
        }

        func finish() async {
            request.withLock { $0.finished = true }
            ready.signal()
        }

        func finish(throwing error: Error) async {
            cancel(error)
        }

        func cancel(_ error: Error = CancellationError()) {
            request.withLock { request in
                request.cancelled = true
                request.writer?.resume(throwing: error)
                request.writer = nil
            }
            ready.signal()
            consumed.signal()
            responses.continuation.finish(throwing: error)
        }

        func read(into destination: UnsafeMutableRawPointer, count: Int) -> Int {
            ready.wait()
            return request.withLock { request in
                if request.cancelled { return -1 }
                let length = min(count, request.frame.count)
                request.frame.copyBytes(to: destination.assumingMemoryBound(to: UInt8.self), count: length)
                request.frame.removeFirst(length)
                if request.frame.isEmpty {
                    request.writer?.resume()
                    request.writer = nil
                } else {
                    ready.signal()
                }
                return length
            }
        }

        func header(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            guard let text = String(bytes: bytes, encoding: .utf8) else { return false }
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("HTTP/") {
                guard line.hasPrefix("HTTP/2 ") else { return false }
                httpStatus = Int(line.dropFirst(7).prefix(3)) ?? 0
            } else if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                switch key {
                case "content-type":
                    grpcContent = value == "application/grpc" || value.hasPrefix("application/grpc+")
                case "grpc-status": status = Int(value).flatMap(Status.Code.init(rawValue:))
                case "grpc-message": message = value.removingPercentEncoding ?? value
                default: metadata.addString(value, forKey: key)
                }
            }
            return !cancelled
        }

        func body(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            guard httpStatus == 200, grpcContent else { return true }
            buffer.append(contentsOf: bytes)
            while buffer.count >= 5 {
                let length = buffer.dropFirst().prefix(4).reduce(0) { ($0 << 8) | Int($1) }
                guard buffer.first == 0, length <= maxMessageBytes else {
                    cancel(RPCError(code: .internalError, message: "Invalid or oversized gRPC response frame."))
                    return false
                }
                guard buffer.count >= length + 5 else { break }
                if !sentMetadata {
                    responses.continuation.yield(.metadata(metadata))
                    metadata = Metadata()
                    sentMetadata = true
                }
                responses.continuation.yield(.message(Array(buffer.dropFirst(5).prefix(length))))
                buffer.removeFirst(length + 5)
                consumed.wait()
                if cancelled { return false }
            }
            return !cancelled
        }

        private func run(_ headers: Metadata) {
            do {
                try transport.perform(self, metadata: headers)
                let result: Status
                if httpStatus != 200 {
                    result = Status(httpStatusCode: httpStatus)
                } else if let status, grpcContent, buffer.isEmpty {
                    result = Status(code: status, message: message)
                } else {
                    throw RPCError(code: .unavailable, message: "Incomplete gRPC response.")
                }
                if result.code == .ok, !sentMetadata { responses.continuation.yield(.metadata(Metadata())) }
                responses.continuation.yield(.status(result, metadata))
                responses.continuation.finish()
                cancel()
            } catch {
                cancel(error)
            }
        }
    }
#endif
