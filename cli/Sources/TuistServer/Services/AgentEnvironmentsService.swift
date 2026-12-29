import Foundation
import Mockable
import OpenAPIRuntime

/// An agent environment (`/api/accounts/:account_handle/sandboxes/agent-environments`): a Claude or Gemini cloud
/// environment whose sessions the account's sandboxes serve. Only the fields `tuist sandbox environment` shows.
public struct ServerAgentEnvironment: Codable, Equatable, Sendable {
    public let id: Int
    public let name: String?
    /// `managed_agents`, `claude_code` or `gemini`; an open string, since the set can grow.
    public let kind: String?
    public let platform: String
    /// The account image its Linux sessions boot, or nil for the default template.
    public let accountImageID: String?
    /// The sandbox template its sessions boot.
    public let template: String

    enum CodingKeys: String, CodingKey {
        case id, name, kind, platform, template
        case accountImageID = "account_image_id"
    }

    public init(id: Int, name: String?, kind: String?, platform: String, accountImageID: String?, template: String) {
        self.id = id
        self.name = name
        self.kind = kind
        self.platform = platform
        self.accountImageID = accountImageID
        self.template = template
    }
}

/// The account's agent environments. Errors are the sandbox API's, `SandboxesServiceError`.
@Mockable
public protocol AgentEnvironmentsServicing: Sendable {
    func listAgentEnvironments(accountHandle: String, serverURL: URL) async throws -> [ServerAgentEnvironment]
    /// Sets the image the environment's sessions boot: one of the account's converted images by ID, or `""` for the
    /// default template. Sessions that already have a sandbox keep theirs.
    func setAgentEnvironmentImage(
        accountHandle: String,
        serverURL: URL,
        agentEnvironmentID: Int,
        accountImageID: String
    ) async throws -> ServerAgentEnvironment
}

public struct AgentEnvironmentsService: AgentEnvironmentsServicing {
    public init() {}

    public func listAgentEnvironments(accountHandle: String, serverURL: URL) async throws -> [ServerAgentEnvironment] {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).listSandboxAgentEnvironments(.init(
                path: .init(account_handle: accountHandle)
            ))
        }
        switch response {
        case let .ok(value):
            return try value.body.json.agent_environments.map {
                ServerAgentEnvironment(
                    id: $0.id,
                    name: $0.name,
                    kind: $0.kind,
                    platform: $0.platform.rawValue,
                    accountImageID: $0.account_image_id,
                    template: $0.template
                )
            }
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func setAgentEnvironmentImage(
        accountHandle: String,
        serverURL: URL,
        agentEnvironmentID: Int,
        accountImageID: String
    ) async throws -> ServerAgentEnvironment {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).updateSandboxAgentEnvironment(.init(
                path: .init(account_handle: accountHandle, agent_environment_id: agentEnvironmentID),
                // The server reads an empty ID as no image: the generated client can't send null.
                body: .json(.init(account_image_id: accountImageID))
            ))
        }
        switch response {
        case let .ok(value):
            let environment = try value.body.json
            return ServerAgentEnvironment(
                id: environment.id,
                name: environment.name,
                kind: environment.kind,
                platform: environment.platform.rawValue,
                accountImageID: environment.account_image_id,
                template: environment.template
            )
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }
}
