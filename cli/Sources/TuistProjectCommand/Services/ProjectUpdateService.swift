import Foundation
import Mockable
import Path
import TuistAlert
import TuistConfigLoader
import TuistEnvironment
import TuistLogging
import TuistOpener
import TuistServer

enum ProjectUpdateServiceError: Equatable, FatalError {
    case missingFullHandle

    var type: ErrorType {
        switch self {
        case .missingFullHandle: .abort
        }
    }

    var description: String {
        switch self {
        case .missingFullHandle:
            return
                "We couldn't update the project because the full handle is missing. You can pass either its value or a path to a Tuist project."
        }
    }
}

struct ProjectUpdateService {
    private let opener: Opening
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let updateProjectService: UpdateProjectServicing

    init(
        opener: Opening = Opener(),
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        updateProjectService: UpdateProjectServicing = UpdateProjectService()
    ) {
        self.opener = opener
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.updateProjectService = updateProjectService
    }

    func run(
        fullHandle: String?,
        defaultBranch: String?,
        visibility: ServerProject.Visibility?,
        path: String?,
        sandboxPrebuildIntervalHours: Int? = nil
    ) async throws {
        let path = try await Environment.current.pathRelativeToWorkingDirectory(path)

        let config = try await configLoader.loadConfig(path: path)
        guard let fullHandle = fullHandle ?? config.fullHandle else {
            throw ProjectUpdateServiceError.missingFullHandle
        }

        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)

        _ = try await updateProjectService.updateProject(
            fullHandle: fullHandle,
            serverURL: serverURL,
            defaultBranch: defaultBranch,
            visibility: visibility,
            sandboxPrebuildIntervalHours: sandboxPrebuildIntervalHours
        )

        AlertController.current.success(
            .alert("The project \(fullHandle) was successfully updated 🎉")
        )
    }
}
