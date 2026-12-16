import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing
import TuistHTTP

import TestCoverageAttribution
@testable import TuistServer

@Suite(.coverageAttribution)
struct UpdateProjectServiceTests {
    @Test(arguments: [nil, 0, 6, 24, 168] as [Int?])
    func sendsThePrebuildScheduleWithoutChangingOtherSettings(hours: Int?) async throws {
        let subject = UpdateProjectService(
            fullHandleService: FullHandleService(),
            makeClient: { url in
                Client(serverURL: url, transport: ScheduleTransport(expectedHours: hours))
            }
        )

        let project = try await subject.updateProject(
            fullHandle: "acme/ios",
            serverURL: URL(string: "https://tuist.example.com")!,
            defaultBranch: nil,
            visibility: nil,
            sandboxPrebuildIntervalHours: hours
        )

        #expect(project.fullName == "acme/ios")
    }

    @Test func rejectsAnUnsupportedInterval() async throws {
        let subject = UpdateProjectService()

        do {
            _ = try await subject.updateProject(
                fullHandle: "acme/ios",
                serverURL: URL(string: "https://tuist.example.com")!,
                defaultBranch: nil,
                visibility: nil,
                sandboxPrebuildIntervalHours: 12
            )
            Issue.record("An unsupported interval must be rejected")
        } catch let UpdateProjectServiceError.badRequest(message) {
            #expect(message == "Prebuild interval must be 0, 6, 24, or 168 hours.")
        }
    }
}

private struct ScheduleTransport: ClientTransport {
    let expectedHours: Int?

    func send(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL _: URL,
        operationID _: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        #expect(request.method == .put)
        #expect(request.path == "/api/projects/acme/ios")
        let body = try #require(body)
        let data = try await Data(collecting: body, upTo: .max)
        let settings = try #require(JSONSerialization.jsonObject(with: data) as? [String: Int])
        #expect(settings == expectedHours.map { ["sandbox_prebuild_interval_hours": $0] } ?? [:])

        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(#"{"id":1,"full_name":"acme/ios","default_branch":"main","visibility":"private","token":""}"#))
    }
}
