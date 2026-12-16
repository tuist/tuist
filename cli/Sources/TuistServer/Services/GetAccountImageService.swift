import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

@Mockable
public protocol GetAccountImageServicing {
    func getAccountImage(accountHandle: String, serverURL: URL, imageID: String) async throws -> ServerAccountImage
}

enum GetAccountImageServiceError: LocalizedError, Equatable {
    case forbidden(String)
    case notFound(String)
    case unknownError(Int)

    var errorDescription: String? {
        switch self {
        case let .forbidden(message), let .notFound(message):
            return message
        case let .unknownError(statusCode):
            return "We could not get the account image due to an unknown Tuist response of \(statusCode)."
        }
    }
}

public struct GetAccountImageService: GetAccountImageServicing {
    public init() {}

    public func getAccountImage(accountHandle: String, serverURL: URL, imageID: String) async throws -> ServerAccountImage {
        let client = Client.authenticated(serverURL: serverURL)
        let response = try await client.getAccountImage(
            .init(path: .init(account_handle: accountHandle, image_id: imageID))
        )
        switch response {
        case let .ok(value): return try value.body.json
        case let .forbidden(value): throw GetAccountImageServiceError.forbidden(try value.body.json.message)
        case let .notFound(value): throw GetAccountImageServiceError.notFound(try value.body.json.message)
        case let .tooManyRequests(value):
            throw AuthorizationThrottledError(retryAfterSeconds: value.headers.retry_hyphen_after.flatMap(Int.init))
        case let .undocumented(statusCode, _): throw GetAccountImageServiceError.unknownError(statusCode)
        }
    }
}
