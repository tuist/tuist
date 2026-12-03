import Foundation
import Testing

@testable import TuistSandboxCommand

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
}
