import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

@Mockable
public protocol RecordBuildReleaseServicing: Sendable {
    func recordBuildRelease(
        fullHandle: String,
        serverURL: URL,
        buildId: String,
        version: String,
        channel: String?,
        releasedAt: String?
    ) async throws -> Components.Schemas.BuildRelease
}

enum RecordBuildReleaseServiceError: LocalizedError, Equatable {
    case rejected(String)
    case endpointUnavailable
    case unknownError(Int)

    var errorDescription: String? {
        switch self {
        case let .rejected(message): return message
        case .endpointUnavailable:
            return "Could not find the build release endpoint. Check the server URL and upgrade your Tuist server to a version that supports build releases."
        case let .unknownError(statusCode):
            return "We could not record the build release due to an unknown Tuist response of \(statusCode)."
        }
    }
}

public struct RecordBuildReleaseService: RecordBuildReleaseServicing {
    private let makeClient: @Sendable (URL) -> Client

    public init() {
        self.init(makeClient: { Client.authenticated(serverURL: $0) })
    }

    init(makeClient: @escaping @Sendable (URL) -> Client) {
        self.makeClient = makeClient
    }

    public func recordBuildRelease(
        fullHandle: String,
        serverURL: URL,
        buildId: String,
        version: String,
        channel: String?,
        releasedAt: String?
    ) async throws -> Components.Schemas.BuildRelease {
        let handles = try FullHandleService().parse(fullHandle)
        let response: Operations.recordBuildRelease.Output
        do {
            response = try await makeClient(serverURL).recordBuildRelease(
                .init(
                    path: .init(account_handle: handles.accountHandle, project_handle: handles.projectHandle, build_id: buildId),
                    body: .json(.init(channel: channel, released_at: releasedAt, version: version))
                )
            )
        } catch let error as ClientError where error.response?.status.code == 404 {
            // Older routers can return HTML instead of the API's JSON error.
            throw RecordBuildReleaseServiceError.endpointUnavailable
        }
        switch response {
        case let .ok(value): return try value.body.json
        case let .badRequest(value): throw RecordBuildReleaseServiceError.rejected(try value.body.json.message)
        case let .unauthorized(value): throw RecordBuildReleaseServiceError.rejected(try value.body.json.message)
        case let .forbidden(value): throw RecordBuildReleaseServiceError.rejected(try value.body.json.message)
        case let .notFound(value):
            let message = try value.body.json.message
            if message == "Not Found" { throw RecordBuildReleaseServiceError.endpointUnavailable }
            throw RecordBuildReleaseServiceError.rejected(message)
        case let .conflict(value): throw RecordBuildReleaseServiceError.rejected(try value.body.json.message)
        case let .tooManyRequests(value):
            throw AuthorizationThrottledError(retryAfterSeconds: value.headers.retry_hyphen_after.flatMap(Int.init))
        case .undocumented(405, _): throw RecordBuildReleaseServiceError.endpointUnavailable
        case let .undocumented(statusCode, _): throw RecordBuildReleaseServiceError.unknownError(statusCode)
        }
    }
}
