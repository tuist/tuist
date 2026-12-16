import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

public typealias ServerAccountImageUsage = Components.Schemas.AccountImageUsage

@Mockable
public protocol GetAccountImageUsageServicing {
    /// Runner jobs and sandboxes that started from any version of the image on each of the last `days` days.
    func getAccountImageUsage(
        accountHandle: String,
        serverURL: URL,
        imageID: String,
        days: Int
    ) async throws -> ServerAccountImageUsage
}

enum GetAccountImageUsageServiceError: LocalizedError, Equatable {
    case badRequest(String)
    case forbidden(String)
    case notFound(String)
    case unknownError(Int)

    var errorDescription: String? {
        switch self {
        case let .badRequest(message), let .forbidden(message), let .notFound(message):
            return message
        case let .unknownError(statusCode):
            return "We could not get the account image's usage due to an unknown Tuist response of \(statusCode)."
        }
    }
}

public struct GetAccountImageUsageService: GetAccountImageUsageServicing {
    public init() {}

    public func getAccountImageUsage(
        accountHandle: String,
        serverURL: URL,
        imageID: String,
        days: Int
    ) async throws -> ServerAccountImageUsage {
        let client = Client.authenticated(serverURL: serverURL)
        let response = try await client.getAccountImageUsage(
            .init(path: .init(account_handle: accountHandle, image_id: imageID), query: .init(days: days))
        )
        switch response {
        case let .ok(value): return try value.body.json
        case let .badRequest(value): throw GetAccountImageUsageServiceError.badRequest(try value.body.json.message)
        case let .forbidden(value): throw GetAccountImageUsageServiceError.forbidden(try value.body.json.message)
        case let .notFound(value): throw GetAccountImageUsageServiceError.notFound(try value.body.json.message)
        case let .tooManyRequests(value):
            throw AuthorizationThrottledError(retryAfterSeconds: value.headers.retry_hyphen_after.flatMap(Int.init))
        case let .undocumented(statusCode, _): throw GetAccountImageUsageServiceError.unknownError(statusCode)
        }
    }
}
