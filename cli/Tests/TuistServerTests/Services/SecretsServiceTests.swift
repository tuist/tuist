import Foundation
import HTTPTypes
import OpenAPIRuntime
import TestCoverageAttribution
import Testing
@testable import TuistServer

@Suite(.coverageAttribution)
struct SecretsServiceTests {
    private let serverURL = URL(string: "https://tuist.dev")!

    @Test(arguments: [400, 403, 422])
    func explainsWhyTheServerRefusedAValue(status: Int) async throws {
        await #expect(throws: SecretsServiceError.refused("the reason")) {
            try await subject(status: status, body: #"{"message":"the reason"}"#)
                .putSecret(accountHandle: "team", serverURL: serverURL, vault: "ios", name: "TOKEN", value: "x")
        }
    }

    @Test(arguments: [403, 502])
    func reportsTheStatusOfAProxysErrorPage(status: Int) async throws {
        await #expect(throws: SecretsServiceError.unknownError(status)) {
            try await subject(status: status, body: "<html></html>", contentType: "text/html")
                .putSecret(accountHandle: "team", serverURL: serverURL, vault: "ios", name: "TOKEN", value: "x")
        }
    }

    @Test func disconnectingReturnsWhatIsStillConnected() async throws {
        let body = #"{"name":"ios","secrets":[],"connections":{"remote_builds":["*"],"workflows":["acme/site"]}}"#
        let subject = subject(status: 200, body: body)
        for (connection, remaining) in [
            (ServerVaultConnection.remoteBuilds(project: "app"), ServerVaultConnection.remoteBuilds(project: "*")),
            (.workflows(repository: "acme/app"), .workflows(repository: "acme/site")),
        ] {
            let result = try await subject
                .disconnectVault(accountHandle: "team", serverURL: serverURL, name: "ios", connection: connection)
            #expect(result == [remaining])
        }
    }

    private func subject(status: Int, body: String, contentType: String = "application/json") -> SecretsService {
        SecretsService(makeClient: { url in
            Client(serverURL: url, transport: StubTransport(status: status, body: body, contentType: contentType))
        })
    }
}

private struct StubTransport: ClientTransport {
    let status: Int
    let body: String
    let contentType: String

    func send(
        _: HTTPRequest,
        body _: HTTPBody?,
        baseURL _: URL,
        operationID _: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var response = HTTPResponse(status: .init(code: status))
        response.headerFields[.contentType] = contentType
        return (response, HTTPBody(body))
    }
}
