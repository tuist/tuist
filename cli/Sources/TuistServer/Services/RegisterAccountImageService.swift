import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

@Mockable
public protocol RegisterAccountImageServicing {
    /// Registers an OCI image by tag or digest, or a Dockerfile for Tuist to build. Registering the same name and
    /// source or Dockerfile again returns the same image.
    func registerAccountImage(
        accountHandle: String,
        serverURL: URL,
        name: String,
        source: String?,
        dockerfile: String?
    ) async throws -> ServerAccountImage
}

enum RegisterAccountImageServiceError: LocalizedError, Equatable {
    case badRequest(String)
    case forbidden(String)
    case unprocessableContent(String)
    case unknownError(Int)

    var errorDescription: String? {
        switch self {
        case let .badRequest(message), let .forbidden(message), let .unprocessableContent(message):
            return message
        case let .unknownError(statusCode):
            return "We could not register the account image due to an unknown Tuist response of \(statusCode)."
        }
    }
}

public struct RegisterAccountImageService: RegisterAccountImageServicing {
    public init() {}

    public func registerAccountImage(
        accountHandle: String,
        serverURL: URL,
        name: String,
        source: String?,
        dockerfile: String?
    ) async throws -> ServerAccountImage {
        let client = Client.authenticated(serverURL: serverURL)
        let response = try await client.registerAccountImage(
            .init(
                path: .init(account_handle: accountHandle),
                body: .json(.init(dockerfile: dockerfile, name: name, source: source))
            )
        )
        switch response {
        case let .created(value): return try value.body.json
        case let .badRequest(value): throw RegisterAccountImageServiceError.badRequest(try value.body.json.message)
        case let .forbidden(value): throw RegisterAccountImageServiceError.forbidden(try value.body.json.message)
        case let .unprocessableContent(value):
            throw RegisterAccountImageServiceError.unprocessableContent(try value.body.json.message)
        case let .tooManyRequests(value):
            throw AuthorizationThrottledError(retryAfterSeconds: value.headers.retry_hyphen_after.flatMap(Int.init))
        case let .undocumented(statusCode, _): throw RegisterAccountImageServiceError.unknownError(statusCode)
        }
    }
}
