import Foundation
import Mockable
import OpenAPIRuntime

public typealias ServerRepositorySnapshotBuild = Components.Schemas.RepositorySnapshotBuild
public typealias ServerRepositorySnapshotBuildDetails = Components.Schemas.RepositorySnapshotBuildDetails
public typealias RepositorySnapshotBuildsPage = Operations.listRepositorySnapshotBuilds.Output.Ok.Body.jsonPayload
public typealias ServerSnapshotBuildPlatform = Operations.createRepositorySnapshotBuild.Input.Body.jsonPayload.platformPayload

/// The snapshot builds that prepare a repository's sandboxes (`/api/accounts/:account_handle/sandboxes/snapshot-builds`),
/// which run the `[sandbox.macos] prebuild` script the repository's `tuist.toml` names. Errors are the sandbox
/// API's, `SandboxesServiceError`.
@Mockable
public protocol RepositorySnapshotsServicing: Sendable {
    func createRepositorySnapshotBuild(
        accountHandle: String,
        serverURL: URL,
        repository: String,
        platform: ServerSnapshotBuildPlatform?,
        xcodeVersion: String?
    ) async throws -> ServerRepositorySnapshotBuild
    func listRepositorySnapshotBuilds(
        accountHandle: String,
        serverURL: URL,
        page: Int,
        pageSize: Int
    ) async throws -> RepositorySnapshotBuildsPage
    func getRepositorySnapshotBuild(
        accountHandle: String,
        serverURL: URL,
        buildID: String
    ) async throws -> ServerRepositorySnapshotBuildDetails
}

public struct RepositorySnapshotsService: RepositorySnapshotsServicing {
    public init() {}

    public func createRepositorySnapshotBuild(
        accountHandle: String,
        serverURL: URL,
        repository: String,
        platform: ServerSnapshotBuildPlatform?,
        xcodeVersion: String?
    ) async throws -> ServerRepositorySnapshotBuild {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).createRepositorySnapshotBuild(.init(
                path: .init(account_handle: accountHandle),
                body: .json(.init(platform: platform, repository: repository, xcode_version: xcodeVersion))
            ))
        }
        switch response {
        case let .created(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func listRepositorySnapshotBuilds(
        accountHandle: String,
        serverURL: URL,
        page: Int,
        pageSize: Int
    ) async throws -> RepositorySnapshotBuildsPage {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).listRepositorySnapshotBuilds(.init(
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

    public func getRepositorySnapshotBuild(
        accountHandle: String,
        serverURL: URL,
        buildID: String
    ) async throws -> ServerRepositorySnapshotBuildDetails {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).getRepositorySnapshotBuild(.init(
                path: .init(account_handle: accountHandle, build_id: buildID)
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

    /// Each operation's generated response has the shape of the shared component schema.
    private static func convert<Value: Decodable>(_ payload: some Encodable) throws -> Value {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Value.self, from: encoder.encode(payload))
    }
}
