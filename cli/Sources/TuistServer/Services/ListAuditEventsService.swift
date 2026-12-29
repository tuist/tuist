import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

public typealias ServerAuditEvents = Operations.listAuditEvents.Output.Ok.Body.jsonPayload
public typealias ServerAuditEventAction = Operations.listAuditEvents.Input.Query.actionPayload
public typealias ServerAuditEventResourceType = Operations.listAuditEvents.Input.Query.resource_typePayload

public enum ListAuditEventsServiceError: LocalizedError, Equatable {
    case refused(String)
    case notFound(String)
    case limited
    case unknownError(Int)

    public var errorDescription: String? {
        switch self {
        case let .refused(message), let .notFound(message): message
        case .limited: "Tuist is limiting requests from this account. Try again in a minute."
        case let .unknownError(statusCode): "Tuist answered the audit log request with an unexpected status \(statusCode)."
        }
    }
}

@Mockable
public protocol ListAuditEventsServicing: Sendable {
    /// Who changed the account's settings, newest first. `after` is the `next_cursor` of the previous page.
    func listAuditEvents(
        accountHandle: String,
        serverURL: URL,
        action: ServerAuditEventAction?,
        resourceType: ServerAuditEventResourceType?,
        pageSize: Int,
        after: Int?
    ) async throws -> ServerAuditEvents
}

public struct ListAuditEventsService: ListAuditEventsServicing {
    public init() {}

    public func listAuditEvents(
        accountHandle: String,
        serverURL: URL,
        action: ServerAuditEventAction?,
        resourceType: ServerAuditEventResourceType?,
        pageSize: Int,
        after: Int?
    ) async throws -> ServerAuditEvents {
        let response = try await Client.authenticated(serverURL: serverURL)
            .listAuditEvents(.init(
                path: .init(account_handle: accountHandle),
                query: .init(action: action, resource_type: resourceType, page_size: pageSize, after: after)
            ))
        switch response {
        case let .ok(value): return try value.body.json
        case let .badRequest(value): throw ListAuditEventsServiceError.refused(try value.body.json.message)
        case let .forbidden(value): throw ListAuditEventsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw ListAuditEventsServiceError.notFound(try value.body.json.message)
        case .tooManyRequests: throw ListAuditEventsServiceError.limited
        case let .undocumented(statusCode, _): throw ListAuditEventsServiceError.unknownError(statusCode)
        }
    }
}
