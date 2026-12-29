import Foundation
import HTTPTypes
import OpenAPIRuntime
import TestCoverageAttribution
import Testing
@testable import TuistServer

@Suite(.coverageAttribution)
struct RecordBuildReleaseServiceTests {
    @Test func recordsRelease() async throws {
        let subject = RecordBuildReleaseService { Client(serverURL: $0, transport: ReleaseTransport(status: .ok)) }
        let release = try await subject.recordBuildRelease(
            fullHandle: "acme/app",
            serverURL: URL(string: "https://tuist.example.com")!,
            buildId: "build-1",
            version: "1.2.0",
            channel: "beta",
            releasedAt: "2026-01-02T12:00:00Z"
        )
        #expect(release.build_id == "build-1")
        #expect(release.channel == "beta")
        #expect(release.version == "1.2.0")
        #expect(release.released_at == "2026-01-02T12:00:00Z")
    }

    @Test(arguments: ["application/json", "text/html"])
    func explainsMissingEndpointOnOlderServers(contentType: String) async throws {
        let subject = RecordBuildReleaseService {
            Client(serverURL: $0, transport: ReleaseTransport(status: .notFound, routerContentType: contentType))
        }
        await #expect(throws: RecordBuildReleaseServiceError.endpointUnavailable) {
            try await subject.recordBuildRelease(
                fullHandle: "acme/app",
                serverURL: URL(string: "https://tuist.example.com")!,
                buildId: "build-1",
                version: "1.2.0",
                channel: nil,
                releasedAt: nil
            )
        }
    }

    @Test(arguments: [HTTPResponse.Status.badRequest, .unauthorized, .forbidden, .notFound, .conflict])
    func preservesServerMessage(status: HTTPResponse.Status) async throws {
        let subject = RecordBuildReleaseService { Client(serverURL: $0, transport: ReleaseTransport(status: status)) }
        await #expect(throws: RecordBuildReleaseServiceError.rejected("Release rejected")) {
            try await subject.recordBuildRelease(
                fullHandle: "acme/app",
                serverURL: URL(string: "https://tuist.example.com")!,
                buildId: "build-1",
                version: "1.2.0",
                channel: nil,
                releasedAt: nil
            )
        }
    }
}

private struct ReleaseTransport: ClientTransport {
    let status: HTTPResponse.Status
    var routerContentType: String?

    func send(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL _: URL,
        operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        #expect(operationID == "recordBuildRelease")
        #expect(request.method == .put)
        #expect(request.path == "/api/projects/acme/app/builds/build-1/release")
        let body = try #require(body)
        let data = try await Data(collecting: body, upTo: .max)
        let payload = try JSONDecoder().decode([String: String].self, from: data)
        var response = HTTPResponse(status: status)
        if let routerContentType {
            response.headerFields[.contentType] = routerContentType
            let message = routerContentType == "text/html" ? "<h1>Not Found</h1>" : #"{"message":"Not Found"}"#
            return (response, HTTPBody(message))
        }
        response.headerFields[.contentType] = "application/json"
        guard status == .ok else {
            #expect(payload == ["version": "1.2.0"])
            return (response, HTTPBody(#"{"message":"Release rejected"}"#))
        }
        #expect(payload == ["version": "1.2.0", "channel": "beta", "released_at": "2026-01-02T12:00:00Z"])
        return (response, HTTPBody(#"""
        {"build_system":"xcode","build_id":"build-1","version":"1.2.0","channel":"beta","released_at":"2026-01-02T12:00:00Z","future_field":true}
        """#))
    }
}
