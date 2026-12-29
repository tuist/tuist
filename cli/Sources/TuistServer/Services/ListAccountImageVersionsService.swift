import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

public typealias ServerAccountImageVersion = Components.Schemas.AccountImageVersion

@Mockable
public protocol ListAccountImageVersionsServicing {
    /// The sources the image converted, newest first.
    func listAccountImageVersions(
        accountHandle: String,
        serverURL: URL,
        imageID: String
    ) async throws -> [ServerAccountImageVersion]
}

enum ListAccountImageVersionsServiceError: LocalizedError, Equatable {
    case forbidden(String)
    case notFound(String)
    case unknownError(Int)

    var errorDescription: String? {
        switch self {
        case let .forbidden(message), let .notFound(message):
            return message
        case let .unknownError(statusCode):
            return "We could not list the account image's versions due to an unknown Tuist response of \(statusCode)."
        }
    }
}

public struct ListAccountImageVersionsService: ListAccountImageVersionsServicing {
    public init() {}

    public func listAccountImageVersions(
        accountHandle: String,
        serverURL: URL,
        imageID: String
    ) async throws -> [ServerAccountImageVersion] {
        let client = Client.authenticated(serverURL: serverURL)
        let response = try await client.listAccountImageVersions(
            .init(path: .init(account_handle: accountHandle, image_id: imageID))
        )
        switch response {
        case let .ok(value): return try value.body.json.versions
        case let .forbidden(value): throw ListAccountImageVersionsServiceError.forbidden(try value.body.json.message)
        case let .notFound(value): throw ListAccountImageVersionsServiceError.notFound(try value.body.json.message)
        case let .tooManyRequests(value):
            throw AuthorizationThrottledError(retryAfterSeconds: value.headers.retry_hyphen_after.flatMap(Int.init))
        case let .undocumented(statusCode, _): throw ListAccountImageVersionsServiceError.unknownError(statusCode)
        }
    }
}
