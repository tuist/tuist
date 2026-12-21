import Foundation
import Noora
import Path
import TuistConfigLoader
import TuistEncodable
import TuistEnvironment
import TuistLogging
import TuistServer

enum ProjectCreateServiceError: Equatable, FatalError {
    case missingBuildSystem

    var type: ErrorType {
        switch self {
        case .missingBuildSystem: .abort
        }
    }

    var description: String {
        switch self {
        case .missingBuildSystem:
            let options = ServerProjectBuildSystem.allCases
                .filter { $0 != .once }
                .map(\.rawValue)
                .joined(separator: ", ")
            return "The --build-system option is required in non-interactive environments. Specify one of: \(options)."
        }
    }
}

protocol ProjectCreateServicing {
    func run(
        fullHandle: String,
        directory: String?,
        buildSystem: ServerProjectBuildSystem?,
        json: Bool
    ) async throws
}

struct ProjectCreateService: ProjectCreateServicing {
    private let createProjectService: CreateProjectServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading

    init(
        createProjectService: CreateProjectServicing = CreateProjectService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.createProjectService = createProjectService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
    }

    func run(
        fullHandle: String,
        directory: String?,
        buildSystem: ServerProjectBuildSystem?,
        json: Bool = false
    ) async throws {
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(directory)
        let config = try await configLoader.loadConfig(path: directoryPath)

        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)

        let resolvedBuildSystem: ServerProjectBuildSystem
        if let buildSystem {
            resolvedBuildSystem = buildSystem
        } else if !Environment.current.isStandardOutputInteractive || Environment.current.isCI {
            throw ProjectCreateServiceError.missingBuildSystem
        } else {
            resolvedBuildSystem = Noora.current.singleChoicePrompt(
                title: "Build system",
                question: "Which build system does your project use?",
                options: ServerProjectBuildSystem.allCases.filter { $0 != .once },
                collapseOnSelection: true
            )
        }

        let project = try await createProjectService.createProject(
            fullHandle: fullHandle,
            buildSystem: resolvedBuildSystem,
            serverURL: serverURL
        )

        if json {
            let encoded = try project.toJSON()
            Logger.current.info(.init(stringLiteral: encoded.toString(prettyPrint: true)), metadata: .json)
            return
        }

        Logger.current.info("Tuist project \(project.fullName) was successfully created 🎉")
    }
}
