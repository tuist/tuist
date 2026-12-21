import Foundation
import HTTPTypes
import OpenAPIRuntime
import TestCoverageAttribution
import Testing
@testable import TuistServer

@Suite(.coverageAttribution)
struct ListDependenciesServiceTests {
    @Test(arguments: ["not_reported", "complete"])
    func distinguishesMissingAndEmptyInventories(status: String) async throws {
        let result = try await list(status: 200, json: """
        {"build_system":"mix","build_id":"b1","status":"\(status)","has_more":false,"dependencies":[]}
        """)
        #expect(result.status == status)
        #expect(result.dependencies.isEmpty)
        #expect(!result.has_more)
    }

    @Test(arguments: [403, 404])
    func propagatesServerErrors(status: Int) async throws {
        let error: ListDependenciesServiceError = status == 403 ? .forbidden("denied") : .notFound("denied")
        await #expect(throws: error) {
            try await list(status: status, json: #"{"message":"denied"}"#)
        }
    }

    @Test func explainsLegacyRouterResponses() async throws {
        await #expect(throws: ListDependenciesServiceError.notFound(
            "Dependency inventory endpoint not found. Check the project handle and whether your Tuist server supports dependency inventories."
        )) {
            try await list(status: 404, json: "Not found", contentType: "text/markdown; charset=utf-8")
        }
    }

    @Test func acceptsNewStatusAndAdditionalFields() async throws {
        let result = try await list(status: 200, json: """
        {"build_system":"mix","build_id":"b1","status":"pending","has_more":false,"dependencies":[],"future":true}
        """)
        #expect(result.status == "pending")
    }

    private func list(
        status: Int,
        json: String,
        contentType: String = "application/json"
    ) async throws -> ServerDependencyInventory {
        let subject = ListDependenciesService(makeClient: { url in
            Client(serverURL: url, transport: InventoryTransport(status: status, json: json, contentType: contentType))
        })
        return try await subject.listDependencies(
            fullHandle: "team/app",
            serverURL: URL(string: "https://tuist.dev")!,
            buildId: "b1",
            page: 2
        )
    }
}

private struct InventoryTransport: ClientTransport {
    let status: Int
    let json: String
    let contentType: String

    func send(
        _ request: HTTPRequest,
        body _: HTTPBody?,
        baseURL _: URL,
        operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        #expect(request.method == .get)
        #expect(request.path == "/api/projects/team/app/dependencies?build_id=b1&page=2")
        #expect(operationID == "listDependencies")
        var response = HTTPResponse(status: .init(code: status))
        response.headerFields[.contentType] = contentType
        return (response, HTTPBody(json))
    }
}
