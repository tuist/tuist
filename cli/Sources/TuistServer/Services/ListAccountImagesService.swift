import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

public typealias ServerAccountImage = Components.Schemas.AccountImage

@Mockable
public protocol ListAccountImagesServicing {
    func listAccountImages(accountHandle: String, serverURL: URL) async throws -> [ServerAccountImage]
}

enum ListAccountImagesServiceError: LocalizedError, Equatable {
    case forbidden(String)
    case unknownError(Int)

    var errorDescription: String? {
        switch self {
        case let .forbidden(message):
            return message
        case let .unknownError(statusCode):
            return "We could not list the account images due to an unknown Tuist response of \(statusCode)."
        }
    }
}

public struct ListAccountImagesService: ListAccountImagesServicing {
    public init() {}

    public func listAccountImages(accountHandle: String, serverURL: URL) async throws -> [ServerAccountImage] {
        let client = Client.authenticated(serverURL: serverURL)
        let response = try await client.listAccountImages(.init(path: .init(account_handle: accountHandle)))
        switch response {
        case let .ok(value): return try value.body.json.images
        case let .forbidden(value): throw ListAccountImagesServiceError.forbidden(try value.body.json.message)
        case let .tooManyRequests(value):
            throw AuthorizationThrottledError(retryAfterSeconds: value.headers.retry_hyphen_after.flatMap(Int.init))
        case let .undocumented(statusCode, _): throw ListAccountImagesServiceError.unknownError(statusCode)
        }
    }
}
