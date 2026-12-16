import Foundation
import Mockable
import OpenAPIRuntime

public typealias ServerSandboxSnapshot = Components.Schemas.SandboxSnapshot
public typealias SandboxSnapshotsPage = Operations.listSandboxSnapshots.Output.Ok.Body.jsonPayload

/// Snapshots of sandboxes' disks (`/api/accounts/:account_handle/sandboxes/snapshots`), which new sandboxes boot from
/// with `snapshot_id`. Each is kept until its `expires_at`. Errors are the sandbox API's, `SandboxesServiceError`.
@Mockable
public protocol SandboxSnapshotsServicing: Sendable {
    func createSnapshot(
        accountHandle: String,
        serverURL: URL,
        sandboxID: String,
        name: String?,
        expiresInSeconds: Int?
    ) async throws -> ServerSandboxSnapshot
    func listSnapshots(accountHandle: String, serverURL: URL, page: Int, pageSize: Int) async throws -> SandboxSnapshotsPage
    func getSnapshot(accountHandle: String, serverURL: URL, snapshotID: String) async throws -> ServerSandboxSnapshot
    func deleteSnapshot(accountHandle: String, serverURL: URL, snapshotID: String) async throws
}

public struct SandboxSnapshotsService: SandboxSnapshotsServicing {
    public init() {}

    public func createSnapshot(
        accountHandle: String,
        serverURL: URL,
        sandboxID: String,
        name: String?,
        expiresInSeconds: Int?
    ) async throws -> ServerSandboxSnapshot {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).createSandboxSnapshot(.init(
                path: .init(account_handle: accountHandle, sandbox_id: sandboxID),
                body: .json(.init(expires_in_seconds: expiresInSeconds, name: name))
            ))
        }
        switch response {
        case let .created(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func listSnapshots(
        accountHandle: String,
        serverURL: URL,
        page: Int,
        pageSize: Int
    ) async throws -> SandboxSnapshotsPage {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).listSandboxSnapshots(.init(
                path: .init(account_handle: accountHandle),
                query: .init(page: page, page_size: pageSize)
            ))
        }
        switch response {
        case let .ok(value): return try value.body.json
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func getSnapshot(accountHandle: String, serverURL: URL, snapshotID: String) async throws -> ServerSandboxSnapshot {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).getSandboxSnapshot(.init(
                path: .init(account_handle: accountHandle, snapshot_id: snapshotID)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func deleteSnapshot(accountHandle: String, serverURL: URL, snapshotID: String) async throws {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).deleteSandboxSnapshot(.init(
                path: .init(account_handle: accountHandle, snapshot_id: snapshotID)
            ))
        }
        switch response {
        case .noContent: return
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    /// Each operation's generated response has the shape of the shared component schema.
    private static func convert<Value: Decodable>(_ payload: some Encodable) throws -> Value {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Value.self, from: encoder.encode(payload))
    }
}
