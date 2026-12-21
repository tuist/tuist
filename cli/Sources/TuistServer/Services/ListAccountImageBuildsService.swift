import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

public typealias ServerAccountImageBuild = Components.Schemas.AccountImageBuild

@Mockable
public protocol ListAccountImageBuildsServicing {
    /// The image's latest builds, newest first, without their output.
    func listAccountImageBuilds(
        accountHandle: String,
        serverURL: URL,
        imageID: String
    ) async throws -> [ServerAccountImageBuild]
}

enum ListAccountImageBuildsServiceError: LocalizedError, Equatable {
    case forbidden(String)
    case notFound(String)
    case unknownError(Int)

    var errorDescription: String? {
        switch self {
        case let .forbidden(message), let .notFound(message):
            return message
        case let .unknownError(statusCode):
            return "We could not list the account image's builds due to an unknown Tuist response of \(statusCode)."
        }
    }
}

public struct ListAccountImageBuildsService: ListAccountImageBuildsServicing {
    public init() {}

    public func listAccountImageBuilds(
        accountHandle: String,
        serverURL: URL,
        imageID: String
    ) async throws -> [ServerAccountImageBuild] {
        let client = Client.authenticated(serverURL: serverURL)
        let response = try await client.listAccountImageBuilds(
            .init(path: .init(account_handle: accountHandle, image_id: imageID))
        )
        switch response {
        case let .ok(value): return try value.body.json.builds
        case let .forbidden(value): throw ListAccountImageBuildsServiceError.forbidden(try value.body.json.message)
        case let .notFound(value): throw ListAccountImageBuildsServiceError.notFound(try value.body.json.message)
        case let .tooManyRequests(value):
            throw AuthorizationThrottledError(retryAfterSeconds: value.headers.retry_hyphen_after.flatMap(Int.init))
        case let .undocumented(statusCode, _): throw ListAccountImageBuildsServiceError.unknownError(statusCode)
        }
    }
}
