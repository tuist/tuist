import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

@Mockable
public protocol DeleteAccountImageServicing {
    func deleteAccountImage(accountHandle: String, serverURL: URL, imageID: String) async throws
}

enum DeleteAccountImageServiceError: LocalizedError, Equatable {
    case forbidden(String)
    case notFound(String)
    case conflict(String)
    case unknownError(Int)

    var errorDescription: String? {
        switch self {
        case let .forbidden(message), let .notFound(message), let .conflict(message):
            return message
        case let .unknownError(statusCode):
            return "We could not delete the account image due to an unknown Tuist response of \(statusCode)."
        }
    }
}

public struct DeleteAccountImageService: DeleteAccountImageServicing {
    public init() {}

    public func deleteAccountImage(accountHandle: String, serverURL: URL, imageID: String) async throws {
        let client = Client.authenticated(serverURL: serverURL)
        let response = try await client.deleteAccountImage(
            .init(path: .init(account_handle: accountHandle, image_id: imageID))
        )
        switch response {
        case .noContent: return
        case let .forbidden(value): throw DeleteAccountImageServiceError.forbidden(try value.body.json.message)
        case let .notFound(value): throw DeleteAccountImageServiceError.notFound(try value.body.json.message)
        case let .conflict(value): throw DeleteAccountImageServiceError.conflict(try value.body.json.message)
        case let .tooManyRequests(value):
            throw AuthorizationThrottledError(retryAfterSeconds: value.headers.retry_hyphen_after.flatMap(Int.init))
        case let .undocumented(statusCode, _): throw DeleteAccountImageServiceError.unknownError(statusCode)
        }
    }
}
