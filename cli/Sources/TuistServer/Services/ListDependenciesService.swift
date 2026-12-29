import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

public typealias ServerDependencyInventory = Operations.listDependencies.Output.Ok.Body.jsonPayload

@Mockable
public protocol ListDependenciesServicing: Sendable {
    func listDependencies(
        fullHandle: String,
        serverURL: URL,
        buildSystem: String?,
        buildId: String,
        page: Int
    ) async throws -> ServerDependencyInventory
}

enum ListDependenciesServiceError: LocalizedError, Equatable {
    case forbidden(String)
    case notFound(String)
    case unknownError(Int)

    var errorDescription: String? {
        switch self {
        case let .forbidden(message), let .notFound(message): return message
        case let .unknownError(statusCode):
            return "We could not list dependencies due to an unknown Tuist response of \(statusCode)."
        }
    }
}

public struct ListDependenciesService: ListDependenciesServicing {
    private let makeClient: @Sendable (URL) -> Client

    public init() {
        self.init(makeClient: { Client.authenticated(serverURL: $0) })
    }

    init(makeClient: @escaping @Sendable (URL) -> Client) {
        self.makeClient = makeClient
    }

    public func listDependencies(
        fullHandle: String,
        serverURL: URL,
        buildSystem: String? = nil,
        buildId: String,
        page: Int
    ) async throws -> ServerDependencyInventory {
        let handles = try FullHandleService().parse(fullHandle)
        let input = Operations.listDependencies.Input(
            path: .init(
                account_handle: handles.accountHandle,
                project_handle: handles.projectHandle
            ),
            query: .init(build_id: buildId, build_system: buildSystem, page: page)
        )
        let response: Operations.listDependencies.Output
        do {
            response = try await makeClient(serverURL).listDependencies(input)
        } catch let error as ClientError where error.response?.status.code == 404 {
            throw ListDependenciesServiceError.notFound(
                "Dependency inventory endpoint not found. Check the project handle and whether your Tuist server supports dependency inventories."
            )
        }
        switch response {
        case let .ok(value): return try value.body.json
        case let .forbidden(value): throw ListDependenciesServiceError.forbidden(try value.body.json.message)
        case let .notFound(value): throw ListDependenciesServiceError.notFound(try value.body.json.message)
        case let .undocumented(statusCode, _): throw ListDependenciesServiceError.unknownError(statusCode)
        }
    }
}
