import Foundation
import Mockable
import OpenAPIRuntime

public typealias ServerPrebuild = Components.Schemas.Prebuild
public typealias ServerPrebuildDetails = Components.Schemas.PrebuildDetails
public typealias PrebuildsPage = Operations.listPrebuilds.Output.Ok.Body.jsonPayload
public typealias ServerPrebuildPlatform = Operations.createPrebuild.Input.Body.jsonPayload.platformPayload

/// The prebuilds that prepare a repository's sandboxes (`/api/accounts/:account_handle/sandboxes/prebuilds`),
/// which run the `[sandbox.macos] prebuild` script the repository's `tuist.toml` names. Errors are the sandbox
/// API's, `SandboxesServiceError`.
@Mockable
public protocol PrebuildsServicing: Sendable {
    func createPrebuild(
        accountHandle: String,
        serverURL: URL,
        repository: String,
        platform: ServerPrebuildPlatform?,
        xcodeVersion: String?,
        osVersion: String?
    ) async throws -> ServerPrebuild
    func listPrebuilds(
        accountHandle: String,
        serverURL: URL,
        page: Int,
        pageSize: Int
    ) async throws -> PrebuildsPage
    func getPrebuild(
        accountHandle: String,
        serverURL: URL,
        buildID: String
    ) async throws -> ServerPrebuildDetails
}

public struct PrebuildsService: PrebuildsServicing {
    public init() {}

    public func createPrebuild(
        accountHandle: String,
        serverURL: URL,
        repository: String,
        platform: ServerPrebuildPlatform?,
        xcodeVersion: String?,
        osVersion: String?
    ) async throws -> ServerPrebuild {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).createPrebuild(.init(
                path: .init(account_handle: accountHandle),
                body: .json(.init(
                    os_version: osVersion,
                    platform: platform,
                    repository: repository,
                    xcode_version: xcodeVersion
                ))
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

    public func listPrebuilds(
        accountHandle: String,
        serverURL: URL,
        page: Int,
        pageSize: Int
    ) async throws -> PrebuildsPage {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).listPrebuilds(.init(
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

    public func getPrebuild(
        accountHandle: String,
        serverURL: URL,
        buildID: String
    ) async throws -> ServerPrebuildDetails {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).getPrebuild(.init(
                path: .init(account_handle: accountHandle, prebuild_id: buildID)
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
