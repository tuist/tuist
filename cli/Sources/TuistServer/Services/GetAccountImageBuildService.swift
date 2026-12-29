import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

@Mockable
public protocol GetAccountImageBuildServicing {
    /// One build of the image with the output of its Dockerfile build.
    func getAccountImageBuild(
        accountHandle: String,
        serverURL: URL,
        imageID: String,
        buildID: String
    ) async throws -> ServerAccountImageBuild
}

enum GetAccountImageBuildServiceError: LocalizedError, Equatable {
    case forbidden(String)
    case notFound(String)
    case unknownError(Int)

    var errorDescription: String? {
        switch self {
        case let .forbidden(message), let .notFound(message):
            return message
        case let .unknownError(statusCode):
            return "We could not get the account image's build due to an unknown Tuist response of \(statusCode)."
        }
    }
}

public struct GetAccountImageBuildService: GetAccountImageBuildServicing {
    public init() {}

    public func getAccountImageBuild(
        accountHandle: String,
        serverURL: URL,
        imageID: String,
        buildID: String
    ) async throws -> ServerAccountImageBuild {
        let client = Client.authenticated(serverURL: serverURL)
        let response = try await client.getAccountImageBuild(
            .init(path: .init(account_handle: accountHandle, image_id: imageID, build_id: buildID))
        )
        switch response {
        case let .ok(value): return try value.body.json
        case let .forbidden(value): throw GetAccountImageBuildServiceError.forbidden(try value.body.json.message)
        case let .notFound(value): throw GetAccountImageBuildServiceError.notFound(try value.body.json.message)
        case let .tooManyRequests(value):
            throw AuthorizationThrottledError(retryAfterSeconds: value.headers.retry_hyphen_after.flatMap(Int.init))
        case let .undocumented(statusCode, _): throw GetAccountImageBuildServiceError.unknownError(statusCode)
        }
    }
}
