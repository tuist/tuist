import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

@Mockable
public protocol BuildAccountImageServicing {
    /// Queues the image's conversion, or returns its current build when one was already requested.
    func buildAccountImage(accountHandle: String, serverURL: URL, imageID: String) async throws -> ServerAccountImage
}

enum BuildAccountImageServiceError: LocalizedError, Equatable {
    case forbidden(String)
    case notFound(String)
    case conflict(String)
    case serviceUnavailable(String)
    case unknownError(Int)

    var errorDescription: String? {
        switch self {
        case let .forbidden(message), let .notFound(message), let .conflict(message), let .serviceUnavailable(message):
            return message
        case let .unknownError(statusCode):
            return "We could not build the account image due to an unknown Tuist response of \(statusCode)."
        }
    }
}

public struct BuildAccountImageService: BuildAccountImageServicing {
    public init() {}

    public func buildAccountImage(accountHandle: String, serverURL: URL, imageID: String) async throws -> ServerAccountImage {
        let client = Client.authenticated(serverURL: serverURL)
        let response = try await client.buildAccountImage(
            .init(path: .init(account_handle: accountHandle, image_id: imageID))
        )
        switch response {
        case let .accepted(value): return try value.body.json
        case let .forbidden(value): throw BuildAccountImageServiceError.forbidden(try value.body.json.message)
        case let .notFound(value): throw BuildAccountImageServiceError.notFound(try value.body.json.message)
        case let .conflict(value): throw BuildAccountImageServiceError.conflict(try value.body.json.message)
        case let .serviceUnavailable(value):
            throw BuildAccountImageServiceError.serviceUnavailable(try value.body.json.message)
        case let .tooManyRequests(value):
            throw AuthorizationThrottledError(retryAfterSeconds: value.headers.retry_hyphen_after.flatMap(Int.init))
        case let .undocumented(statusCode, _): throw BuildAccountImageServiceError.unknownError(statusCode)
        }
    }
}
