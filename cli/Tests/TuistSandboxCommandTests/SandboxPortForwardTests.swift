import Foundation
import Testing

import TestCoverageAttribution
@testable import TuistSandboxCommand

@Suite(.coverageAttribution)
struct SandboxPortForwardTests {
    @Test func ports_accept_one_port_or_local_and_sandbox_ports() throws {
        #expect(try SandboxPortForward.ports("3200") == (3200, 3200))
        #expect(try SandboxPortForward.ports("8080:3200") == (8080, 3200))
        // A local port of 0 picks a free one; the sandbox port never is 0.
        #expect(try SandboxPortForward.ports("0:3200") == (0, 3200))
        for invalid in ["0", "3200:0", "70000", "a", "1:2:3", ":3200", "8080:"] {
            #expect(throws: SandboxPortForwardError.invalidPorts(invalid)) { try SandboxPortForward.ports(invalid) }
        }
    }

    @Test func connect_url_keeps_the_server_path_and_uses_websocket_schemes() {
        let id = "8738528f-825e-48ae-8f8d-b654958ddda2"
        #expect(
            SandboxPortForward.connectURL(
                serverURL: URL(string: "https://tuist.dev")!,
                accountHandle: "acme",
                sandboxID: id,
                port: 3200
            )
            .absoluteString == "wss://tuist.dev/api/accounts/acme/sandboxes/\(id)/ports/3200/connect"
        )
        #expect(
            SandboxPortForward.connectURL(
                serverURL: URL(string: "http://localhost:8080/tuist/")!,
                accountHandle: "acme",
                sandboxID: id,
                port: 80
            )
            .absoluteString == "ws://localhost:8080/tuist/api/accounts/acme/sandboxes/\(id)/ports/80/connect"
        )
    }

    @Test func reverse_targets_take_a_host_or_default_to_this_machines_loopback() throws {
        #expect(try SandboxPortForward.reverseTarget("8443:test-env.internal:443") == (8443, "test-env.internal", 443))
        #expect(try SandboxPortForward.reverseTarget("8443:3000") == (8443, "127.0.0.1", 3000))
        #expect(try SandboxPortForward.reverseTarget("8443:[::1]:443") == (8443, "::1", 443))
        for invalid in ["8443", "8443:::1:443", "0:host:443", "8443:host:0", "8443::443", "a:host:1", "8443:[x:1"] {
            #expect(throws: SandboxPortForwardError.invalidReverseTarget(invalid)) {
                try SandboxPortForward.reverseTarget(invalid)
            }
        }
    }

    @Test func reverse_urls_listen_and_claim_announced_connections() {
        let id = "8738528f-825e-48ae-8f8d-b654958ddda2"
        let server = URL(string: "https://tuist.dev")!
        #expect(
            SandboxPortForward.listenURL(serverURL: server, accountHandle: "acme", sandboxID: id, port: 8443)
                .absoluteString == "wss://tuist.dev/api/accounts/acme/sandboxes/\(id)/ports/8443/listen"
        )
        #expect(
            SandboxPortForward.connectURL(
                serverURL: server,
                accountHandle: "acme",
                sandboxID: id,
                port: 8443,
                connection: "abcd"
            )
            .absoluteString == "wss://tuist.dev/api/accounts/acme/sandboxes/\(id)/ports/8443/connect?connection=abcd"
        )
    }

    @Test func resuming_keeps_a_reverse_connection_and_replaces_the_session() {
        let claim = URL(string: "wss://tuist.dev/api/accounts/acme/sandboxes/x/ports/8443/connect?connection=abcd")!
        let started = SandboxPortForward.url(claim, session: "new")
        #expect(started.absoluteString.hasSuffix("connect?connection=abcd&session=new"))
        #expect(SandboxPortForward.url(started, session: "ef01").absoluteString.hasSuffix("connect?connection=abcd&session=ef01"))
    }

    @Test func records_parse_across_frames_that_split_them() throws {
        typealias Record = SandboxForwardRecord
        let stream = Record.encode(Record.data, Data("hello".utf8)) + Record.encode(Record.ack, count: 258)
            + Record.encode(Record.fin)
        var parser = Record.Parser()
        var records: [(UInt8, Data)] = []
        // One byte per frame: no frame holds a whole header.
        for byte in stream {
            parser.append(Data([byte]))
            while let record = try parser.next() {
                records.append(record)
            }
        }
        #expect(records.map(\.0) == [Record.data, Record.ack, Record.fin])
        #expect(records[0].1 == Data("hello".utf8))
        #expect(Record.count(records[1].1) == 258)
        #expect(records[2].1.isEmpty)

        var oversized = Record.Parser()
        oversized.append(Data([Record.data, 0, 2, 0, 0]))
        #expect(throws: Record.Parser.Invalid.self) { try oversized.next() }
    }

    @Test func a_session_sends_again_what_the_sandbox_did_not_acknowledge() async {
        let session = SandboxForwardSession()
        await session.append(Data("abcdef".utf8))
        let first = await session.next(from: 0, limit: 4, stop: { false })
        #expect(first?.data == Data("abcd".utf8))
        #expect(first?.ended == false)
        // The WebSocket dropped after the sandbox received two bytes: the resume sends from there, not from 4.
        session.acknowledge(2)
        session.endLocal()
        let resumed = await session.next(from: 2, limit: 64, stop: { false })
        #expect(resumed?.offset == 2)
        #expect(resumed?.data == Data("cdef".utf8))
        #expect(resumed?.ended == true)
        // An offset the sandbox already acknowledged past starts from what it still lacks.
        session.acknowledge(5)
        let late = await session.next(from: 0, limit: 64, stop: { false })
        #expect(late?.offset == 5)
        #expect(late?.data == Data("f".utf8))
        // An acknowledgement beyond what was sent is ignored rather than dropping bytes.
        session.acknowledge(99)
        #expect(await session.next(from: 5, limit: 64, stop: { false })?.data == Data("f".utf8))
    }

    @Test func a_session_sends_at_most_a_window_ahead_of_what_the_sandbox_acknowledged() async {
        let session = SandboxForwardSession()
        await session.append(Data("abcdef".utf8))
        session.endLocal()
        #expect(await session.next(from: 0, limit: 3, window: 4, stop: { false })?.data == Data("abc".utf8))
        // Three bytes are in flight, so only one more fits, and the stream has not ended with it.
        let second = await session.next(from: 3, limit: 3, window: 4, stop: { false })
        #expect(second?.data == Data("d".utf8))
        #expect(second?.ended == false)
        // The sandbox acknowledged one byte, which makes room for one more.
        session.acknowledge(1)
        #expect(await session.next(from: 4, limit: 3, window: 4, stop: { false })?.data == Data("e".utf8))
        session.acknowledge(5)
        let last = await session.next(from: 5, limit: 3, window: 4, stop: { false })
        #expect(last?.data == Data("f".utf8))
        #expect(last?.ended == true)
    }

    @Test func a_tunnel_carries_connections_as_streams_of_one_websocket() async throws {
        let server = FakeTunnelServer()
        let tunnel = SandboxPortTunnel { server.connect() }
        let url = URL(string: "wss://tuist.dev/api/accounts/a/sandboxes/b/ports/3200/connect?session=new")!

        guard case let .stream(first, firstSession) = await tunnel.open(url),
              case let .stream(second, _) = await tunnel.open(url)
        else { Issue.record("no streams"); return }
        #expect(server.connections == 1)
        #expect(firstSession == "s1")
        #expect(server.requests == [["session": "new"], ["session": "new"]])

        // The server echoes each stream's bytes on that stream only.
        try await second.send(Data("two".utf8))
        try await first.send(Data("one".utf8))
        #expect(try await first.receive() == Data("one".utf8))
        #expect(try await second.receive() == Data("two".utf8))

        first.close()
        await #expect(throws: (any Error).self) { try await first.receive() }
        try await second.send(Data("still".utf8))
        #expect(try await second.receive() == Data("still".utf8))
    }

    @Test func a_new_sessions_stream_sends_before_the_answer_only_when_the_server_holds_the_bytes() async throws {
        let server = FakeTunnelServer(earlyData: true)
        let tunnel = SandboxPortTunnel { server.connect() }
        let url = URL(string: "wss://tuist.dev/x/connect?session=new")!

        guard case let .early(stream, answer) = await tunnel.open(url, early: true)
        else { Issue.record("expected an early stream"); return }
        try await stream.send(Data("hello".utf8))
        guard case .opened(session: "s1") = await answer.value else { Issue.record("expected s1"); return }
        #expect(try await stream.receive() == Data("hello".utf8))
        #expect(server.requests == [["session": "new", "early": "true"]])

        // A resumed session has bytes to agree on first, so it waits for the answer.
        let resumed = URL(string: "wss://tuist.dev/x/connect?session=cd")!
        guard case .stream = await tunnel.open(resumed, early: true) else { Issue.record("expected a stream"); return }
        #expect(server.requests.last == ["session": "cd"])

        // A host without sessions refuses early bytes; later opens send none.
        server.answer = .refused(409, code: "sessions_unsupported")
        server.answerOnce = true
        guard case let .early(_, refused) = await tunnel.open(url, early: true),
              case .refused(409, code: "sessions_unsupported") = await refused.value
        else { Issue.record("expected sessions_unsupported"); return }
        await tunnel.refuseEarlyData()
        guard case .stream = await tunnel.open(url, early: true) else { Issue.record("expected a stream"); return }
        #expect(server.requests.last == ["session": "new"])
    }

    @Test func a_server_without_early_data_gets_none() async {
        let server = FakeTunnelServer()
        let tunnel = SandboxPortTunnel { server.connect() }
        guard case .stream = await tunnel.open(URL(string: "wss://tuist.dev/x/connect?session=new")!, early: true)
        else { Issue.record("expected a stream"); return }
        #expect(server.requests == [["session": "new"]])
    }

    @Test func a_tunnel_passes_a_reverse_connection_and_a_resumed_session() async {
        let server = FakeTunnelServer()
        let tunnel = SandboxPortTunnel { server.connect() }
        let url = URL(string: "wss://tuist.dev/api/accounts/a/sandboxes/b/ports/8443/connect?connection=ab&session=cd")!
        _ = await tunnel.open(url)
        #expect(server.requests == [["connection": "ab", "session": "cd"]])
    }

    @Test func a_server_without_tunnels_is_asked_once() async {
        let server = FakeTunnelServer(status: 404)
        let tunnel = SandboxPortTunnel { server.connect() }
        let url = URL(string: "wss://tuist.dev/x/connect?session=new")!
        guard case .unsupported = await tunnel.open(url), case .unsupported = await tunnel.open(url)
        else { Issue.record("expected no tunnel"); return }
        #expect(server.connections == 1)
    }

    @Test func an_expired_tunnel_is_replaced_and_a_refused_stream_keeps_its_status() async {
        let server = FakeTunnelServer()
        let tunnel = SandboxPortTunnel { server.connect() }
        let url = URL(string: "wss://tuist.dev/x/connect?session=new")!
        _ = await tunnel.open(url)
        server.answer = .expired
        server.answerOnce = true
        guard case .stream = await tunnel.open(url) else { Issue.record("expected a stream"); return }
        #expect(server.connections == 2)
        server.answer = .refused(404)
        guard case .refused(404) = await tunnel.open(url) else { Issue.record("expected 404"); return }
        #expect(server.connections == 2)
    }
}

/// A tunnel server that opens every stream (session `s<id>`) and echoes its bytes.
private final class FakeTunnelServer: @unchecked Sendable {
    enum Answer: Equatable {
        case open
        case expired
        case refused(Int, code: String = "x")
    }

    private let lock = NSLock()
    private let status: Int
    private let earlyData: Bool
    private var _connections = 0
    private var _requests: [[String: String]] = []
    private var _answer = Answer.open
    private var _answerOnce = false

    init(status: Int = 101, earlyData: Bool = false) {
        self.status = status
        self.earlyData = earlyData
    }

    var connections: Int { lock.withLock { _connections } }
    var requests: [[String: String]] { lock.withLock { _requests } }
    var answer: Answer {
        get { lock.withLock { _answer } }
        set { lock.withLock { _answer = newValue } }
    }

    /// The next answer applies to the next open only, after which streams open again.
    var answerOnce: Bool {
        get { lock.withLock { _answerOnce } }
        set { lock.withLock { _answerOnce = newValue } }
    }

    func connect() -> (status: Int?, channel: SandboxForwardChannel?, earlyData: Bool) {
        lock.withLock { _connections += 1 }
        return (status, status == 101 ? FakeTunnelChannel(server: self) : nil, earlyData)
    }

    /// The server's answers to one client message.
    func handle(_ message: Data) -> [Data] {
        typealias Tunnel = SandboxPortTunnelConnection
        let bytes = [UInt8](message)
        let id = bytes[1 ... 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let payload = Data(bytes.dropFirst(5))
        switch bytes[0] {
        case Tunnel.open:
            let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] ?? [:]
            let request = object.mapValues { "\($0 as? Bool == true ? "true" : $0)" }
            let answer: Answer = lock.withLock {
                _requests.append(request)
                let answer = _answer
                if _answerOnce {
                    _answer = .open
                    _answerOnce = false
                }
                return answer
            }
            switch answer {
            case .open:
                return [Tunnel.message(Tunnel.opened, id, Data(#"{"session":"s\#(id)"}"#.utf8))]
            case .expired:
                return [Tunnel.message(Tunnel.error, id, Data(#"{"status":410,"code":"tunnel_expired"}"#.utf8))]
            case let .refused(status, code):
                return [Tunnel.message(Tunnel.error, id, Data(#"{"status":\#(status),"code":"\#(code)"}"#.utf8))]
            }
        case Tunnel.data:
            return [Tunnel.message(Tunnel.data, id, payload)]
        default:
            return []
        }
    }
}

private final class FakeTunnelChannel: SandboxForwardChannel, @unchecked Sendable {
    private let server: FakeTunnelServer
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private var iterator: AsyncThrowingStream<Data, Error>.AsyncIterator

    init(server: FakeTunnelServer) {
        self.server = server
        let (messages, continuation) = AsyncThrowingStream.makeStream(of: Data.self)
        self.continuation = continuation
        iterator = messages.makeAsyncIterator()
    }

    func send(_ data: Data) async throws {
        for answer in server.handle(data) {
            continuation.yield(answer)
        }
    }

    func receive() async throws -> Data {
        guard let data = try await iterator.next() else { throw SandboxWebSocket.Closed() }
        return data
    }

    func close() {
        continuation.finish()
    }
}
