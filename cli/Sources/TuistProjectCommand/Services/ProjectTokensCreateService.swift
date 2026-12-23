import Foundation
import Path
import TuistAlert
import TuistConfigLoader
import TuistEnvironment
import TuistServer

protocol ProjectTokensCreateServicing {
    func run(
        fullHandle: String,
        directory: String?
    ) async throws
}

struct ProjectTokensCreateService: ProjectTokensCreateServicing {
    private let createProjectTokenService: CreateProjectTokenServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading
    private let write: (String) -> Void

    init(
        createProjectTokenService: CreateProjectTokenServicing = CreateProjectTokenService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader(),
        write: @escaping (String) -> Void = { print($0) }
    ) {
        self.createProjectTokenService = createProjectTokenService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
        self.write = write
    }

    func run(
        fullHandle: String,
        directory: String?
    ) async throws {
        AlertController.current.warning(.alert(
            "Project tokens are deprecated in favor of account tokens",
            takeaway: "Learn more: https://tuist.dev/en/docs/guides/server/authentication#account-tokens"
        ))

        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(directory)
        let config = try await configLoader.loadConfig(path: directoryPath)
        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)

        let token = try await createProjectTokenService.createProjectToken(
            fullHandle: fullHandle,
            serverURL: serverURL
        )

        // Print to stdout rather than log: the session log is uploaded with the run, and everyone who can read
        // the project's runs can download it.
        write(token)
    }
}
