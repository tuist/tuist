import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

public typealias ServerVault = Operations.listVaults.Output.Ok.Body.jsonPayload.vaultsPayloadPayload
public typealias ServerVaultEvents = Operations.listVaultEvents.Output.Ok.Body.jsonPayload
public typealias ServerVaultEventType = Operations.listVaultEvents.Input.Query._typePayload

public enum SecretsServiceError: LocalizedError, Equatable {
    case refused(String)
    case notFound(String)
    case limited
    case unknownError(Int)

    public var errorDescription: String? {
        switch self {
        case let .refused(message), let .notFound(message): message
        case .limited: "Tuist is limiting requests from this account. Try again in a minute."
        case let .unknownError(statusCode): "Tuist answered the secrets request with an unexpected status \(statusCode)."
        }
    }
}

/// What can receive a vault's secrets.
public enum ServerVaultConnection: Equatable, Sendable {
    /// The remote builds of the project with this handle, or of all of them for `*`.
    case remoteBuilds(project: String)
    /// The workflows of the GitHub repository with this `owner/name`.
    case workflows(repository: String)
}

/// An account's vaults and their secrets (`/api/accounts/:account_handle/vaults`), whose values never come back.
@Mockable
public protocol SecretsServicing: Sendable {
    func listVaults(accountHandle: String, serverURL: URL) async throws -> [ServerVault]
    /// The log, newest first. `after` is the `next_cursor` of the previous page.
    func listVaultEvents(
        accountHandle: String,
        serverURL: URL,
        vault: String?,
        secret: String?,
        type: ServerVaultEventType?,
        pageSize: Int,
        after: Int?
    ) async throws -> ServerVaultEvents
    func createVault(accountHandle: String, serverURL: URL, name: String) async throws
    func deleteVault(accountHandle: String, serverURL: URL, name: String) async throws
    /// Lets the jobs of `connection` receive the vault's secrets.
    func connectVault(accountHandle: String, serverURL: URL, name: String, connection: ServerVaultConnection) async throws
    /// Returns the connections of the same kind the vault still has.
    func disconnectVault(
        accountHandle: String,
        serverURL: URL,
        name: String,
        connection: ServerVaultConnection
    ) async throws -> [ServerVaultConnection]
    /// Creates the secret, or changes its value.
    func putSecret(accountHandle: String, serverURL: URL, vault: String, name: String, value: String) async throws
    func deleteSecret(accountHandle: String, serverURL: URL, vault: String, name: String) async throws
}

public struct SecretsService: SecretsServicing {
    private let makeClient: @Sendable (URL) -> Client

    public init() {
        self.init(makeClient: { Client.authenticated(serverURL: $0) })
    }

    init(makeClient: @escaping @Sendable (URL) -> Client) {
        self.makeClient = makeClient
    }

    public func listVaults(accountHandle: String, serverURL: URL) async throws -> [ServerVault] {
        let response = try await send {
            try await makeClient(serverURL)
                .listVaults(.init(path: .init(account_handle: accountHandle)))
        }
        switch response {
        case let .ok(value): return try value.body.json.vaults
        case let .badRequest(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .forbidden(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw SecretsServiceError.notFound(try value.body.json.message)
        case .tooManyRequests: throw SecretsServiceError.limited
        case let .undocumented(statusCode, _): throw SecretsServiceError.unknownError(statusCode)
        }
    }

    public func listVaultEvents(
        accountHandle: String,
        serverURL: URL,
        vault: String?,
        secret: String?,
        type: ServerVaultEventType?,
        pageSize: Int,
        after: Int?
    ) async throws -> ServerVaultEvents {
        let response = try await send {
            try await makeClient(serverURL)
                .listVaultEvents(.init(
                    path: .init(account_handle: accountHandle),
                    query: .init(vault_name: vault, secret_name: secret, _type: type, page_size: pageSize, after: after)
                ))
        }
        switch response {
        case let .ok(value): return try value.body.json
        case let .badRequest(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .forbidden(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw SecretsServiceError.notFound(try value.body.json.message)
        case .tooManyRequests: throw SecretsServiceError.limited
        case let .undocumented(statusCode, _): throw SecretsServiceError.unknownError(statusCode)
        }
    }

    public func createVault(accountHandle: String, serverURL: URL, name: String) async throws {
        let response = try await send {
            try await makeClient(serverURL)
                .createVault(.init(path: .init(account_handle: accountHandle), body: .json(.init(name: name))))
        }
        switch response {
        case .ok: return
        case let .badRequest(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .forbidden(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw SecretsServiceError.notFound(try value.body.json.message)
        case let .unprocessableContent(value): throw SecretsServiceError.refused(try value.body.json.message)
        case .tooManyRequests: throw SecretsServiceError.limited
        case let .undocumented(statusCode, _): throw SecretsServiceError.unknownError(statusCode)
        }
    }

    public func deleteVault(accountHandle: String, serverURL: URL, name: String) async throws {
        let response = try await send {
            try await makeClient(serverURL)
                .deleteVault(.init(path: .init(account_handle: accountHandle, vault_name: name)))
        }
        switch response {
        case .noContent: return
        case let .badRequest(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .forbidden(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw SecretsServiceError.notFound(try value.body.json.message)
        case .tooManyRequests: throw SecretsServiceError.limited
        case let .undocumented(statusCode, _): throw SecretsServiceError.unknownError(statusCode)
        }
    }

    public func connectVault(
        accountHandle: String,
        serverURL: URL,
        name: String,
        connection: ServerVaultConnection
    ) async throws {
        let body: Operations.connectVault.Input.Body.jsonPayload = switch connection {
        case let .remoteBuilds(project): .init(feature: .remote_builds, project: project)
        case let .workflows(repository): .init(feature: .workflows, repository: repository)
        }
        let response = try await send {
            try await makeClient(serverURL)
                .connectVault(.init(
                    path: .init(account_handle: accountHandle, vault_name: name),
                    body: .json(body)
                ))
        }
        switch response {
        case .ok: return
        case let .badRequest(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .forbidden(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw SecretsServiceError.notFound(try value.body.json.message)
        case let .unprocessableContent(value): throw SecretsServiceError.refused(try value.body.json.message)
        case .tooManyRequests: throw SecretsServiceError.limited
        case let .undocumented(statusCode, _): throw SecretsServiceError.unknownError(statusCode)
        }
    }

    public func disconnectVault(
        accountHandle: String,
        serverURL: URL,
        name: String,
        connection: ServerVaultConnection
    ) async throws -> [ServerVaultConnection] {
        let query: Operations.disconnectVault.Input.Query = switch connection {
        case let .remoteBuilds(project): .init(feature: .remote_builds, project: project)
        case let .workflows(repository): .init(feature: .workflows, repository: repository)
        }
        let response = try await send {
            try await makeClient(serverURL)
                .disconnectVault(.init(
                    path: .init(account_handle: accountHandle, vault_name: name),
                    query: query
                ))
        }
        switch response {
        case let .ok(value):
            let connections = try value.body.json.connections
            return switch connection {
            case .remoteBuilds: (connections.remote_builds ?? []).map { .remoteBuilds(project: $0) }
            case .workflows: (connections.workflows ?? []).map { .workflows(repository: $0) }
            }
        case let .badRequest(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .forbidden(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw SecretsServiceError.notFound(try value.body.json.message)
        case let .unprocessableContent(value): throw SecretsServiceError.refused(try value.body.json.message)
        case .tooManyRequests: throw SecretsServiceError.limited
        case let .undocumented(statusCode, _): throw SecretsServiceError.unknownError(statusCode)
        }
    }

    public func putSecret(
        accountHandle: String,
        serverURL: URL,
        vault: String,
        name: String,
        value: String
    ) async throws {
        let response = try await send {
            try await makeClient(serverURL)
                .putVaultSecret(.init(
                    path: .init(account_handle: accountHandle, vault_name: vault, secret_name: name),
                    body: .json(.init(value: value))
                ))
        }
        switch response {
        case .ok: return
        case let .badRequest(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .forbidden(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw SecretsServiceError.notFound(try value.body.json.message)
        case let .unprocessableContent(value): throw SecretsServiceError.refused(try value.body.json.message)
        case .tooManyRequests: throw SecretsServiceError.limited
        case let .undocumented(statusCode, _): throw SecretsServiceError.unknownError(statusCode)
        }
    }

    public func deleteSecret(accountHandle: String, serverURL: URL, vault: String, name: String) async throws {
        let response = try await send {
            try await makeClient(serverURL)
                .deleteVaultSecret(.init(path: .init(account_handle: accountHandle, vault_name: vault, secret_name: name)))
        }
        switch response {
        case .ok: return
        case let .badRequest(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .forbidden(value): throw SecretsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw SecretsServiceError.notFound(try value.body.json.message)
        case let .unprocessableContent(value): throw SecretsServiceError.refused(try value.body.json.message)
        case .tooManyRequests: throw SecretsServiceError.limited
        case let .undocumented(statusCode, _): throw SecretsServiceError.unknownError(statusCode)
        }
    }

    /// A proxy's error page in front of Tuist fails the generated client's decoding; report its status instead.
    private func send<Output>(_ operation: () async throws -> Output) async throws -> Output {
        do {
            return try await operation()
        } catch let error as ClientError {
            guard let statusCode = error.response?.status.code, statusCode >= 400 else { throw error }
            throw SecretsServiceError.unknownError(statusCode)
        }
    }
}
