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
}
