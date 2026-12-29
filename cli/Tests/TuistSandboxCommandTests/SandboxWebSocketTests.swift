#if canImport(FoundationNetworking)
    import Crypto
    import Foundation
    import TestCoverageAttribution
    import Testing

    @testable import TuistSandboxCommand

    #if canImport(Glibc)
        import Glibc
    #elseif canImport(Musl)
        import Musl
    #endif

    /// The Linux WebSocket client against a loopback peer that plays the proxy and then the server on one connection.
    @Suite(.coverageAttribution)
    struct SandboxWebSocketTests {
        @Test func opens_through_an_authenticated_proxy_and_carries_binary_messages() async throws {
            let peer = try LoopbackPeer()
            async let served: [String] = peer.serve { connection in
                let connect = try connection.head()
                guard connect.contains("Proxy-Authorization: Basic \(Data("u:p".utf8).base64EncodedString())") else {
                    try connection.write(Data("HTTP/1.1 407 Proxy Authentication Required\r\n\r\n".utf8))
                    return [connect]
                }
                try connection.write(Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8))
                let upgrade = try connection.head()
                let key = upgrade.components(separatedBy: "\r\n")
                    .first { $0.lowercased().hasPrefix("sec-websocket-key:") }?
                    .split(separator: ":", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces) ?? ""
                let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)))
                    .base64EncodedString()
                // A frame in the same write as the 101 must still reach the client.
                try connection.write(
                    Data(
                        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\nX-Tuist-Port-Session: abc\r\n\r\n"
                            .utf8
                    ) + Data([0x82, 5]) + Data("hello".utf8)
                )
                let message = try connection.clientFrame()
                // A close frame ends the client's stream.
                try connection.write(Data([0x88, 0]))
                return [connect, upgrade, String(decoding: message, as: UTF8.self)]
            }

            let opened = try await NIOWebSocketClient.open(
                URL(string: "ws://sandbox.test/api/ports/3200/connect?session=new")!,
                authorization: "Bearer token",
                variables: ["HTTP_PROXY": "http://u:p@127.0.0.1:\(peer.port)"]
            )
            #expect(opened.status == 101)
            #expect(opened.headers["x-tuist-port-session"] == "abc")
            let socket = try #require(opened.socket)
            #expect(try await socket.receive() == Data("hello".utf8))
            try await socket.send(Data("world".utf8))
            await #expect(throws: (any Error).self) { try await socket.receive() }
            socket.close()

            let seen = try await served
            try #require(seen.count == 3)
            let (connect, upgrade, message) = (seen[0], seen[1], seen[2])
            #expect(connect.hasPrefix("CONNECT sandbox.test:80 HTTP/1.1\r\n"))
            #expect(upgrade.hasPrefix("GET /api/ports/3200/connect?session=new HTTP/1.1\r\n"))
            #expect(upgrade.contains("Authorization: Bearer token\r\n"))
            #expect(message == "world")
        }

        @Test func a_refused_upgrade_returns_its_status_without_a_socket() async throws {
            let peer = try LoopbackPeer()
            async let served: [String] = peer.serve { connection in
                _ = try connection.head()
                try connection.write(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8))
                return []
            }
            let opened = try await NIOWebSocketClient.open(
                URL(string: "ws://127.0.0.1:\(peer.port)/connect")!,
                authorization: "Bearer token",
                variables: [:]
            )
            #expect(opened.status == 404)
            #expect(opened.socket == nil)
            _ = try await served
        }

        @Test func a_proxy_that_refuses_the_tunnel_fails_the_open() async throws {
            let peer = try LoopbackPeer()
            async let served: [String] = peer.serve { connection in
                _ = try connection.head()
                try connection.write(Data("HTTP/1.1 407 Proxy Authentication Required\r\n\r\n".utf8))
                return []
            }
            await #expect(throws: SandboxWebSocketError.self) {
                try await NIOWebSocketClient.open(
                    URL(string: "ws://sandbox.test/connect")!,
                    authorization: "Bearer token",
                    variables: ["HTTP_PROXY": "http://127.0.0.1:\(peer.port)"]
                )
            }
            _ = try await served
        }
    }

    /// One accepted loopback connection, read and written with blocking calls off the cooperative pool. Its accept and
    /// reads give up after 10 seconds, so a lost message fails the test instead of hanging it.
    private final class LoopbackPeer: @unchecked Sendable {
        let socket: Int32
        let port: Int

        init() throws {
            (socket, port) = try SandboxPortForward.listen(port: 0)
            Self.limitReads(socket)
        }

        private static func limitReads(_ fd: Int32) {
            var limit = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        }

        func serve(_ body: @escaping @Sendable (Connection) throws -> [String]) async throws -> [String] {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async { [socket] in
                    let fd = accept(socket, nil, nil)
                    close(socket)
                    Self.limitReads(fd)
                    let connection = Connection(fd: fd)
                    defer { close(fd) }
                    continuation.resume(with: Result { try body(connection) })
                }
            }
        }

        struct Connection {
            struct Ended: Error {}
            let fd: Int32

            private func read(_ count: Int) throws -> Data {
                var bytes = [UInt8](repeating: 0, count: count)
                var offset = 0
                while offset < count {
                    let n = bytes[offset...].withUnsafeMutableBytes { readBytes(fd, $0.baseAddress, $0.count) }
                    guard n > 0 else { throw Ended() }
                    offset += n
                }
                return Data(bytes)
            }

            /// An HTTP head, read a byte at a time so nothing after it is consumed.
            func head() throws -> String {
                var data = Data()
                while !data.hasSuffix(Data("\r\n\r\n".utf8)) {
                    data.append(try read(1))
                }
                return String(decoding: data, as: UTF8.self)
            }

            /// A masked frame of fewer than 126 bytes, as the client sends one, unmasked.
            func clientFrame() throws -> Data {
                let header = try read(2)
                let length = Int(header[1] & 0x7F)
                let mask = try read(4)
                return Data(try read(length).enumerated().map { $0.element ^ mask[$0.offset % 4] })
            }

            func write(_ data: Data) throws {
                let written = data.withUnsafeBytes { writeBytes(fd, $0.baseAddress, $0.count) }
                guard written == data.count else { throw Ended() }
            }
        }
    }

    /// `read(2)` and `write(2)`, which `Connection`'s own methods shadow inside it.
    private func readBytes(_ fd: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
        read(fd, buffer, count)
    }

    private func writeBytes(_ fd: Int32, _ buffer: UnsafeRawPointer?, _ count: Int) -> Int {
        write(fd, buffer, count)
    }

    extension Data {
        fileprivate func hasSuffix(_ suffix: Data) -> Bool {
            count >= suffix.count && self[(endIndex - suffix.count)...] == suffix
        }
    }
#endif
