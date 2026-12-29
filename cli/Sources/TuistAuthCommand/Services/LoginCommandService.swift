import Foundation
import Mockable
import Path
import TuistConfigLoader
import TuistEnvironment
import TuistOIDC
import TuistServer
import TuistUserInputReader

@Mockable
public protocol LoginCommandServicing {
    func run(
        email: String?,
        password: String?,
        serverURL: String?,
        onEvent: @escaping (LoginCommandServiceEvent) async -> Void
    ) async throws
}

public enum LoginCommandServiceEvent: CustomStringConvertible {
    case userCode(String)
    case openingBrowser(URL)
    case waitForAuthentication
    case oidcAuthenticating
    case completed

    public var description: String {
        switch self {
        case let .userCode(userCode):
            "Your Tuist sign-in code:\n\n    \(userCode)\n\nCheck or enter this code in your browser to approve this device."
        case let .openingBrowser(url):
            "Opening \(url.absoluteString) to start the authentication flow"
        case .waitForAuthentication:
            "Press CTRL + C once to cancel the process."
        case .oidcAuthenticating:
            "Authenticating with OIDC..."
        case .completed:
            "Successfully logged in."
        }
    }
}

public struct LoginCommandService: LoginCommandServicing {
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let serverSessionController: ServerSessionControlling
    private let userInputReader: UserInputReading
    private let authenticateService: AuthenticateServicing
    private let ciOIDCAuthenticator: CIOIDCAuthenticating
    private let exchangeOIDCTokenService: ExchangeOIDCTokenServicing
    private let retryProvider: RetryProviding
    private let configLoader: ConfigLoading

    public init(
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        serverSessionController: ServerSessionControlling = ServerSessionController(),
        userInputReader: UserInputReading = UserInputReader(),
        authenticateService: AuthenticateServicing = AuthenticateService(),
        ciOIDCAuthenticator: CIOIDCAuthenticating = CIOIDCAuthenticator(),
        exchangeOIDCTokenService: ExchangeOIDCTokenServicing = ExchangeOIDCTokenService(),
        retryProvider: RetryProviding = RetryProvider(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.serverEnvironmentService = serverEnvironmentService
        self.serverSessionController = serverSessionController
        self.userInputReader = userInputReader
        self.authenticateService = authenticateService
        self.ciOIDCAuthenticator = ciOIDCAuthenticator
        self.exchangeOIDCTokenService = exchangeOIDCTokenService
        self.retryProvider = retryProvider
        self.configLoader = configLoader
    }

    public func run(
        email: String?,
        password: String?,
        serverURL: String?,
        onEvent: @escaping (LoginCommandServiceEvent) async -> Void
    ) async throws {
        let resolvedServerURL: URL

        if let serverURL {
            guard let url = URL(string: serverURL) else {
                throw LoginCommandServiceError.invalidServerURL(serverURL)
            }
            resolvedServerURL = try serverEnvironmentService.url(configServerURL: url)
        } else if let envURL = Environment.current.tuistVariables["TUIST_URL"],
                  let url = URL(string: envURL)
        {
            resolvedServerURL = try serverEnvironmentService.url(configServerURL: url)
        } else {
            let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(nil)
            let config = try await configLoader.loadConfig(path: directoryPath)
            resolvedServerURL = try serverEnvironmentService.url(configServerURL: config.url)
        }

        if email != nil || password != nil {
            try await authenticateWithEmailAndPassword(
                email: email,
                password: password,
                serverURL: resolvedServerURL
            )
        } else if Environment.current.isCI || Environment.current.isAmpOrb
            || Environment.current.devinOutpostStateDirectory != nil
            || Environment.current.variables["TUIST_OIDC_TOKEN"] != nil
        {
            try await authenticateWithCIOIDC(serverURL: resolvedServerURL, onEvent: onEvent)
        } else {
            try await authenticateWithBrowserLogin(serverURL: resolvedServerURL, onEvent: onEvent)
        }
        await onEvent(.completed)
    }

    private func authenticateWithCIOIDC(
        serverURL: URL,
        onEvent: @escaping (LoginCommandServiceEvent) async -> Void
    ) async throws {
        await onEvent(.oidcAuthenticating)

        let oidcToken = try await retryProvider.runWithRetries {
            try await ciOIDCAuthenticator.fetchOIDCToken()
        }
        let accessToken = try await exchangeOIDCTokenService.exchangeOIDCToken(
            oidcToken: oidcToken,
            serverURL: serverURL
        )

        try await ServerCredentialsStore.current.store(
            credentials: ServerCredentials(accessToken: accessToken),
            serverURL: serverURL
        )
    }

    private func authenticateWithEmailAndPassword(
        email: String?,
        password: String?,
        serverURL: URL
    ) async throws {
        if email == nil || password == nil,
           !Environment.current.isStandardInputInteractive || Environment.current.isCI
        {
            throw LoginCommandServiceError.missingCredentialsInNonInteractiveMode
        }
        let email = email ?? userInputReader.readString(asking: "Email:")
        let password = password ?? userInputReader.readString(asking: "Password:")

        let authenticationTokens = try await authenticateService.authenticate(
            email: email,
            password: password,
            serverURL: serverURL
        )

        try await ServerCredentialsStore.current.store(
            credentials: ServerCredentials(
                accessToken: authenticationTokens.accessToken,
                refreshToken: authenticationTokens.refreshToken
            ),
            serverURL: serverURL
        )
    }

    private func authenticateWithBrowserLogin(
        serverURL: URL,
        onEvent: @escaping (LoginCommandServiceEvent) async -> Void
    ) async throws {
        guard Environment.current.isStandardInputInteractive else {
            throw LoginCommandServiceError.browserLoginRequiresInteractiveTerminal
        }
        try await serverSessionController.authenticate(
            serverURL: serverURL,
            deviceCodeType: .cli,
            onUserCode: { userCode in
                await onEvent(.userCode(userCode))
            },
            onOpeningBrowser: { authURL in
                await onEvent(.openingBrowser(authURL))
            },
            onAuthWaitBegin: {
                await onEvent(.waitForAuthentication)
            }
        )
    }
}

extension LoginCommandServicing {
    public func run(
        email: String? = nil,
        password: String? = nil,
        serverURL: String? = nil
    ) async throws {
        try await run(
            email: email,
            password: password,
            serverURL: serverURL,
            onEvent: { event in
                print(event.description)
            }
        )
    }
}

enum LoginCommandServiceError: LocalizedError, Equatable {
    case invalidServerURL(String)
    case missingCredentialsInNonInteractiveMode
    case browserLoginRequiresInteractiveTerminal

    var errorDescription: String? {
        switch self {
        case let .invalidServerURL(url):
            return "Invalid server URL: \(url)"
        case .missingCredentialsInNonInteractiveMode:
            return "Cannot prompt for missing email or password in a non-interactive environment. Pass both --email and --password, or authenticate with TUIST_TOKEN or OIDC."
        case .browserLoginRequiresInteractiveTerminal:
            return "Interactive browser login requires a terminal. Set TUIST_TOKEN, use OIDC (TUIST_OIDC_TOKEN), or pass --email and --password."
        }
    }
}
