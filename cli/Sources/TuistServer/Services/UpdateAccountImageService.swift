import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

@Mockable
public protocol UpdateAccountImageServicing {
    /// Starts building a new source or Dockerfile for the image; with neither, its tag resolves again or its
    /// Dockerfile builds again. The image keeps its source until the update converts.
    func updateAccountImage(
        accountHandle: String,
        serverURL: URL,
        imageID: String,
        source: String?,
        dockerfile: String?
    ) async throws -> ServerAccountImage
}

enum UpdateAccountImageServiceError: LocalizedError, Equatable {
    case forbidden(String)
    case notFound(String)
    case conflict(String)
    case unprocessableContent(String)
    case serviceUnavailable(String)
    case unknownError(Int)

    var errorDescription: String? {
        switch self {
        case let .forbidden(message), let .notFound(message), let .conflict(message),
             let .unprocessableContent(message), let .serviceUnavailable(message):
            return message
        case let .unknownError(statusCode):
            return "We could not update the account image due to an unknown Tuist response of \(statusCode)."
        }
    }
}

public struct UpdateAccountImageService: UpdateAccountImageServicing {
    public init() {}

    public func updateAccountImage(
        accountHandle: String,
        serverURL: URL,
        imageID: String,
        source: String?,
        dockerfile: String?
    ) async throws -> ServerAccountImage {
        let client = Client.authenticated(serverURL: serverURL)
        let response = try await client.updateAccountImage(
            .init(
                path: .init(account_handle: accountHandle, image_id: imageID),
                body: .json(.init(dockerfile: dockerfile, source: source))
            )
        )
        switch response {
        case let .accepted(value): return try value.body.json
        case let .forbidden(value): throw UpdateAccountImageServiceError.forbidden(try value.body.json.message)
        case let .notFound(value): throw UpdateAccountImageServiceError.notFound(try value.body.json.message)
        case let .conflict(value): throw UpdateAccountImageServiceError.conflict(try value.body.json.message)
        case let .unprocessableContent(value):
            throw UpdateAccountImageServiceError.unprocessableContent(try value.body.json.message)
        case let .serviceUnavailable(value):
            throw UpdateAccountImageServiceError.serviceUnavailable(try value.body.json.message)
        case let .tooManyRequests(value):
            throw AuthorizationThrottledError(retryAfterSeconds: value.headers.retry_hyphen_after.flatMap(Int.init))
        case let .undocumented(statusCode, _): throw UpdateAccountImageServiceError.unknownError(statusCode)
        }
    }
}
