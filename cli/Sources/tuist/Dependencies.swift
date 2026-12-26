import FileSystem
import Foundation
import Noora
import Path
import TuistCargoCommand
import TuistConstants
import TuistEnvironment
import TuistLogging
import TuistNooraExtension
import TuistServer
import TuistSupport

#if os(Windows)
    import ucrt
#endif

#if os(macOS)
    import TuistExtension
    import TuistKit
    import TuistLoader

    #if canImport(TuistCacheEE)
        import TuistCacheEE
    #endif
#endif

private enum DependenciesError: LocalizedError {
    case exclusiveOptionError(String, String)

    var errorDescription: String? {
        switch self {
        case let .exclusiveOptionError(option1, option2):
            "Cannot use --\(option1) and --\(option2) at the same time."
        }
    }
}

private func initEnv() throws {
    let arguments: [String]
    if let cargoArguments = CargoCommand.delegatedArguments(in: CommandLine.arguments) {
        arguments = Array(CommandLine.arguments.prefix(CommandLine.arguments.count - cargoArguments.count - 1))
    } else {
        arguments = CommandLineArguments.beforePassthrough(CommandLine.arguments)
    }
    if arguments.contains("--quiet"), arguments.contains("--verbose") {
        throw DependenciesError.exclusiveOptionError("quiet", "verbose")
    }

    if arguments.contains("--quiet"), arguments.contains("--json") {
        throw DependenciesError.exclusiveOptionError("quiet", "json")
    }

    func enable(_ key: String) {
        #if os(Windows)
            _putenv_s(key, "true")
        #else
            setenv(key, "true", 1)
        #endif
    }

    if arguments.contains("--verbose") {
        enable("TUIST_CONFIG_VERBOSE")
    }

    if arguments.contains("--quiet") {
        enable(Constants.EnvironmentVariables.quiet)
    }
}

func initDependencies(_ action: (SessionPaths) async throws -> Void) async throws {
    try initEnv()
    try await Environment.$current.withValue(Environment()) {
        try await withDependencies(action)
    }
}

struct IgnoreOutputPipeline: StandardPipelining {
    func write(content _: String) {}
}

#if os(Windows)
    /// Noora's StandardErrorPipeline only writes on Linux and macOS.
    private struct WindowsErrorPipeline: StandardPipelining {
        func write(content: String) {
            try? FileHandle.standardError.write(contentsOf: Data(content.utf8))
        }
    }
#endif

func initNoora(jsonThroughNoora: Bool = false) -> Noora {
    let suppressOutput = MachineReadableOutput.isEnabled(arguments: Environment.current.arguments)
        || MachineReadableOutput.isQuiet(arguments: Environment.current.arguments)
    let output: any StandardPipelining = suppressOutput && !jsonThroughNoora ? IgnoreOutputPipeline() : StandardOutputPipeline()
    #if os(Windows)
        let error = WindowsErrorPipeline()
    #else
        let error = StandardErrorPipeline()
    #endif
    return Noora(standardPipelines: StandardPipelines(output: output, error: error), logger: Logger.current)
}

#if os(macOS)
    private func withDependencies(_ action: (SessionPaths) async throws -> Void) async throws {
        ThreadDumpSignalHandler.installIfEnabled()

        let sessionController = SessionController()
        let (loggerHandler, sessionPaths) = try await sessionController.setup(
            stateDirectory: Environment.current.stateDirectory
        )
        LoggingSystem.bootstrap(loggerHandler)
        sessionController.scheduleMaintenance(stateDirectory: Environment.current.stateDirectory)

        let logger = Logger(label: "dev.tuist.cli", factory: loggerHandler)

        try await withAdditionalMiddlewares {
            try await withInitializedManifestLoader {
                try await ServerAuthenticationConfig.$current.withValue(ServerAuthenticationConfig(backgroundRefresh: true)) {
                    try await Noora.$current.withValue(initNoora()) {
                        try await Logger.$current.withValue(logger) {
                            try await ServerCredentialsStore.$current
                                .withValue(ServerCredentialsStore(backend: .fileSystem)) {
                                    try await CachedValueStore.$current.withValue(CachedValueStore(backend: .fileSystem)) {
                                        try await Extension.$hashCacheService
                                            .withValue(HashCacheCommandService()) {
                                                try await withCacheService {
                                                    try await action(sessionPaths)
                                                }
                                            }
                                    }
                                }
                        }
                    }
                }
            }
        }
    }

    func withAdditionalMiddlewares(_ action: () async throws -> Void) async throws {
        try await action()
    }

    func withCacheService(_ action: () async throws -> Void) async throws {
        #if canImport(TuistCacheEE)
            try await Extension.$cacheService
                .withValue(CacheWarmCommandService()) {
                    try await action()
                }
        #else
            try await action()
        #endif
    }

    private func withInitializedManifestLoader(_ action: () async throws -> Void) async throws {
        let useCache = if Environment.current.variables[Constants.EnvironmentVariables.cacheManifests] != nil {
            Environment.current.isVariableTruthy(Constants.EnvironmentVariables.cacheManifests)
        } else {
            true
        }
        return try await ManifestLoader.$current.withValue(useCache ? CachedManifestLoader() : ManifestLoader()) {
            return try await action()
        }
    }

    /// - Parameter redact: Applied to what the session's log file records, not to what the terminal shows.
    func withLoggerForNoora(
        logFilePath: AbsolutePath,
        redact: @escaping @Sendable (String) -> String = { CredentialRedactor.redact(message: $0) },
        _ action: () async throws -> Void
    ) async throws {
        let loggerHandler: (@Sendable (String) -> any LogHandler)?
        do {
            let fileSystem = FileSystem()
            try await fileSystem.touch(logFilePath)
            loggerHandler = try Logger.loggerHandlerForNoora(logFilePath: logFilePath, redact: redact)
        } catch {
            loggerHandler = nil
        }

        if let loggerHandler {
            try await Logger.$current.withValue(Logger(label: "dev.tuist.cli", factory: loggerHandler)) {
                try await action()
            }
        } else {
            try await action()
        }
    }
#else
    private func withDependencies(_ action: (SessionPaths) async throws -> Void) async throws {
        let stateDirectory = Environment.current.stateDirectory
        let sessionId = UUID().uuidString
        let sessionDirectory = stateDirectory.appending(components: ["sessions", sessionId])
        let logFilePath = sessionDirectory.appending(component: "logs.txt")
        let networkFilePath = sessionDirectory.appending(component: "network.har")

        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: sessionDirectory.pathString) {
            try fileManager.createDirectory(atPath: sessionDirectory.pathString, withIntermediateDirectories: true)
        }
        // Logs can hold secrets, so other users of the machine can't read them. Some file systems have no permissions.
        #if os(Windows)
            try Environment.restrictAccess(to: sessionDirectory.pathString)
        #else
            try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessionDirectory.pathString)
        #endif
        fileManager.createFile(atPath: logFilePath.pathString, contents: nil)

        let sessionPaths = SessionPaths(
            sessionId: sessionId,
            sessionDirectory: sessionDirectory,
            logFilePath: logFilePath,
            networkFilePath: networkFilePath
        )

        let loggingConfig =
            if CommandLine.arguments.contains("--json") {
                LoggingConfig(
                    loggerType: .json,
                    verbose: Environment.current.isVerbose
                )
            } else {
                LoggingConfig.default()
            }

        let loggerHandler = try Logger.defaultLoggerHandler(config: loggingConfig, logFilePath: logFilePath)
        LoggingSystem.bootstrap(loggerHandler)
        let logger = Logger(label: "dev.tuist.cli", factory: loggerHandler)

        try await ServerAuthenticationConfig.$current.withValue(ServerAuthenticationConfig(backgroundRefresh: false)) {
            try await Noora.$current.withValue(initNoora()) {
                try await Logger.$current.withValue(logger) {
                    try await ServerCredentialsStore.$current
                        .withValue(
                            ServerCredentialsStore(
                                backend: .fileSystem,
                                configDirectory: Environment.current.configDirectory
                            )
                        ) {
                            try await CachedValueStore.$current.withValue(CachedValueStore(backend: .fileSystem)) {
                                try await action(sessionPaths)
                            }
                        }
                }
            }
        }
    }

    /// Session paths for Linux - simplified version without HAR recording
    public struct SessionPaths: Sendable {
        public let sessionId: String
        public let sessionDirectory: AbsolutePath
        public let logFilePath: AbsolutePath
        public let networkFilePath: AbsolutePath

        public init(
            sessionId: String,
            sessionDirectory: AbsolutePath,
            logFilePath: AbsolutePath,
            networkFilePath: AbsolutePath
        ) {
            self.sessionId = sessionId
            self.sessionDirectory = sessionDirectory
            self.logFilePath = logFilePath
            self.networkFilePath = networkFilePath
        }
    }

    /// - Parameter redact: Applied to what the session's log file records, not to what the terminal shows.
    func withLoggerForNoora(
        logFilePath: AbsolutePath,
        redact: @escaping @Sendable (String) -> String = { CredentialRedactor.redact(message: $0) },
        _ action: () async throws -> Void
    ) async throws {
        let loggerHandler: (@Sendable (String) -> any LogHandler)?
        do {
            let fileSystem = FileSystem()
            try await fileSystem.touch(logFilePath)
            loggerHandler = try Logger.loggerHandlerForNoora(logFilePath: logFilePath, redact: redact)
        } catch {
            loggerHandler = nil
        }

        if let loggerHandler {
            try await Logger.$current.withValue(Logger(label: "dev.tuist.cli", factory: loggerHandler)) {
                try await action()
            }
        } else {
            try await action()
        }
    }
#endif
