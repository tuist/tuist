import Foundation
import Path
import TuistConfigLoader
import TuistConstants
import TuistEnvironment
import TuistServer

public protocol WhoamiServicing {
    func run(
        directory: String?,
        serverURL: String?,
        json: Bool
    ) async throws
}

private struct WhoamiJSONOutput: Encodable {
    let account: String
    let serverURL: String

    enum CodingKeys: String, CodingKey {
        case account
        case serverURL = "server_url"
    }
}

public struct WhoamiService: WhoamiServicing {
    private let serverAuthenticationController: ServerAuthenticationControlling
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading
    private let write: (String) -> Void

    public init(
        serverAuthenticationController: ServerAuthenticationControlling = ServerAuthenticationController(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader(),
        write: @escaping (String) -> Void = { print($0) }
    ) {
        self.serverAuthenticationController = serverAuthenticationController
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
        self.write = write
    }

    public init(
        serverSessionController _: ServerSessionControlling,
        serverAuthenticationController: ServerAuthenticationControlling = ServerAuthenticationController(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader(),
        write: @escaping (String) -> Void = { print($0) }
    ) {
        self.init(
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: write
        )
    }

    public func run(
        directory: String?,
        serverURL: String?,
        json: Bool = false
    ) async throws {
        let resolvedServerURL: URL

        if let serverURL {
            guard let url = URL(string: serverURL) else {
                throw WhoamiServiceError.invalidServerURL(serverURL)
            }
            resolvedServerURL = try serverEnvironmentService.url(configServerURL: url)
        } else {
            let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(directory)
            let config = try await configLoader.loadConfig(path: directoryPath)
            resolvedServerURL = try serverEnvironmentService.url(configServerURL: config.url)
        }

        guard let token = try await serverAuthenticationController.authenticationToken(
            serverURL: resolvedServerURL
        ) else {
            throw ServerSessionControllerError.unauthenticated
        }

        // Print to stdout rather than log: on Linux the logger writes notices only to the session log, so
        // scripts and agents read nothing and take an empty answer for being signed out.
        let identity: String
        switch token {
        case let .user(accessToken: accessToken, refreshToken: _):
            if let username = accessToken.preferredUsername {
                identity = username
            } else if let email = accessToken.email {
                identity = email
            } else {
                identity = "Authenticated as user"
            }
        case let .account(accessToken):
            if let username = accessToken.preferredUsername {
                identity = "\(username) (account token)"
            } else if let email = accessToken.email {
                identity = "\(email) (account token)"
            } else {
                identity = "Authenticated with an account token"
            }
        case .project:
            if Environment.current.tuistVariables[Constants.EnvironmentVariables.token] != nil {
                identity = "Authenticated with a project token (TUIST_TOKEN)"
            } else if Environment.current.tuistVariables[Constants.EnvironmentVariables.deprecatedToken] != nil {
                identity = "Authenticated with a project token (TUIST_CONFIG_TOKEN)"
            } else if Environment.current.tuistVariables["TUIST_CONFIG_CLOUD_TOKEN"] != nil {
                identity = "Authenticated with a project token (TUIST_CONFIG_CLOUD_TOKEN)"
            } else {
                identity = "Authenticated with a project token"
            }
        }

        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(
                WhoamiJSONOutput(account: identity, serverURL: resolvedServerURL.absoluteString)
            )
            if let encoded = String(data: data, encoding: .utf8) {
                write(encoded)
            }
        } else {
            write(identity)
        }
    }
}

enum WhoamiServiceError: LocalizedError, Equatable {
    case invalidServerURL(String)

    var errorDescription: String? {
        switch self {
        case let .invalidServerURL(url):
            return "Invalid server URL: \(url)"
        }
    }
}
