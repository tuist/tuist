import FileSystem
import Foundation
import Path
import TuistConfigLoader
import TuistCore
import TuistServer
import TuistSupport

enum AnalyticsUploadCommandServiceError: LocalizedError, Equatable {
    case invalidServerURL(String)
    case uploadTimedOut

    var errorDescription: String? {
        switch self {
        case let .invalidServerURL(url):
            return "Invalid server URL: \(url)"
        case .uploadTimedOut:
            return "Run metadata upload timed out."
        }
    }
}

struct AnalyticsUploadCommandService {
    private let fileSystem: FileSysteming
    private let uploadAnalyticsService: UploadAnalyticsServicing
    private let configLoader: ConfigLoading
    private let bestEffortUploadTimeout: Duration
    private let commandEventFactory: CommandEventFactory
    private let serverAuthenticationController: ServerAuthenticationControlling

    init(
        fileSystem: FileSysteming = FileSystem(),
        uploadAnalyticsService: UploadAnalyticsServicing = UploadAnalyticsService(),
        configLoader: ConfigLoading = ConfigLoader(),
        bestEffortUploadTimeout: Duration = .seconds(15),
        commandEventFactory: CommandEventFactory = CommandEventFactory(),
        serverAuthenticationController: ServerAuthenticationControlling = ServerAuthenticationController()
    ) {
        self.fileSystem = fileSystem
        self.uploadAnalyticsService = uploadAnalyticsService
        self.configLoader = configLoader
        self.bestEffortUploadTimeout = bestEffortUploadTimeout
        self.commandEventFactory = commandEventFactory
        self.serverAuthenticationController = serverAuthenticationController
    }

    func run(
        eventFilePath: String,
        fullHandle: String,
        serverURL: String,
        sessionDirectory: String? = nil,
        projectPath: String? = nil,
        prepareEvent: Bool = false
    ) async throws {
        let eventPath = try AbsolutePath(validating: eventFilePath)
        let sessionDirectory = try sessionDirectory.map { try AbsolutePath(validating: $0) }
        try await withCleanup(of: eventPath) {
            guard let url = URL(string: serverURL) else {
                throw AnalyticsUploadCommandServiceError.invalidServerURL(serverURL)
            }

            let commandEvent: CommandEvent
            if prepareEvent {
                let info: TrackableCommandInfo = try await fileSystem.readJSONFile(at: eventPath)
                let path: AbsolutePath
                if let projectPath {
                    path = try AbsolutePath(validating: projectPath)
                } else {
                    path = try await CommandArguments.path(in: info.commandArguments)
                }
                commandEvent = try await commandEventFactory.make(from: info, path: path)
            } else {
                commandEvent = try await fileSystem.readJSONFile(at: eventPath)
            }
            let optionalAuthentication = await resolveOptionalAuthentication(
                commandArguments: commandEvent.commandArguments,
                projectPath: projectPath
            )
            try await ServerAuthenticationConfig.withOptionalAuthentication(optionalAuthentication) {
                if prepareEvent, optionalAuthentication {
                    let token = try? await serverAuthenticationController.authenticationToken(
                        serverURL: url,
                        refreshIfNeeded: true
                    )
                    if token == nil { return }
                }
                try await withTimeout(
                    bestEffortUploadTimeout,
                    onTimeout: {
                        throw AnalyticsUploadCommandServiceError.uploadTimedOut
                    },
                    action: {
                        _ = try await uploadAnalyticsService.upload(
                            commandEvent: commandEvent,
                            fullHandle: fullHandle,
                            serverURL: url,
                            sessionDirectory: sessionDirectory
                        )
                    }
                )
            }
        }
    }

    private func resolveOptionalAuthentication(commandArguments: [String], projectPath: String?) async -> Bool {
        let path: AbsolutePath?
        if let projectPath {
            path = try? AbsolutePath(validating: projectPath)
        } else {
            path = try? await CommandArguments.path(in: commandArguments)
        }
        guard let path,
              let config = try? await configLoader.loadConfig(path: path)
        else { return false }

        return config.project.optionalAuthentication
    }

    private func withCleanup<T>(
        of path: AbsolutePath,
        _ operation: () async throws -> T
    ) async throws -> T {
        let result: Result<T, Error>

        do {
            result = .success(try await operation())
        } catch {
            result = .failure(error)
        }

        try? await fileSystem.remove(path)
        return try result.get()
    }
}
