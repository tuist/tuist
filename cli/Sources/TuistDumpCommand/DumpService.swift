import FileSystem
import Foundation
import Path
import TuistAlert
import TuistConstants
import TuistEnvironment
import TuistLogging
import TuistRootDirectoryLocator

enum DumpServiceError: FatalError {
    case manifestNotFound(DumpableManifest, AbsolutePath)
    case manifestOutputMissing(AbsolutePath)
    case manifestDecodingFailed(AbsolutePath, Error)
    case gitPluginUnsupported(String)
    case swiftToolchainUnavailable(String)

    var description: String {
        switch self {
        case let .manifestNotFound(manifest, path):
            "\(manifest.fileNames(in: path)[0]) not found at path \(path.pathString)"
        case let .manifestOutputMissing(path):
            "Evaluating \(path.pathString) printed no manifest. Make sure it declares a top-level manifest constant, such as `let project = Project(...)`."
        case let .manifestDecodingFailed(path, error):
            "Couldn't decode the manifest at \(path.pathString): \(error)"
        case let .gitPluginUnsupported(url):
            "tuist dump on Linux supports only local plugins, but Tuist.swift declares the git plugin \(url)."
        case let .swiftToolchainUnavailable(error):
            "tuist dump on Linux evaluates manifests with the Swift toolchain on PATH, such as the one in the swift Docker image, but couldn't run swiftc: \(error)"
        }
    }

    var type: ErrorType { .abort }
}

struct DumpService {
    private let evaluator: ManifestEvaluator
    private let fileSystem: FileSysteming
    private let rootDirectoryLocator: RootDirectoryLocating

    init(
        evaluator: ManifestEvaluator = ManifestEvaluator(),
        fileSystem: FileSysteming = FileSystem(),
        rootDirectoryLocator: RootDirectoryLocating = RootDirectoryLocator()
    ) {
        self.evaluator = evaluator
        self.fileSystem = fileSystem
        self.rootDirectoryLocator = rootDirectoryLocator
    }

    func run(path: String?, manifest: DumpableManifest) async throws {
        let currentDirectory = try await Environment.current.currentWorkingDirectory()
        let directory = try path.map { try AbsolutePath(validating: $0, relativeTo: currentDirectory) } ?? currentDirectory
        let json = try await dump(manifest, at: directory)
        Logger.current.notice("\(json)", metadata: .json)
    }

    func dump(_ manifest: DumpableManifest, at directory: AbsolutePath) async throws -> String {
        let manifestPath = try await locate(manifest, in: directory)
        let projectDescription = try await evaluator.projectDescription()
        let rootDirectory: AbsolutePath = try await rootDirectoryLocator.locate(from: directory) ?? directory
        // Even `dump config` evaluates the configuration under its own manifestEnvironment, as on macOS.
        let (options, config) = try await evaluationOptions(
            rootDirectory: rootDirectory,
            projectDescription: projectDescription
        )
        // Without a manifestEnvironment, a second evaluation of the same configuration prints the same JSON.
        if let config, config.path == manifestPath, options.manifestEnvironment.isEmpty {
            return try manifest.json(from: config.data, manifestPath: manifestPath)
        }

        return try await Environment.$additionalManifestEnvironmentKeys.withValue(options.manifestEnvironment) {
            var helperModules: [SwiftModule] = []
            if manifest.importsHelpers {
                helperModules = try await helpers(
                    rootDirectory: rootDirectory,
                    options: options,
                    projectDescription: projectDescription
                )
            }
            let data = try await evaluator.evaluate(
                manifestPath,
                projectDescription: projectDescription,
                helpers: helperModules
            )
            return try manifest.json(from: data, manifestPath: manifestPath)
        }
    }

    private func locate(_ manifest: DumpableManifest, in directory: AbsolutePath) async throws -> AbsolutePath {
        for fileName in manifest.fileNames(in: directory) {
            let path = directory.appending(component: fileName)
            if try await fileSystem.exists(path) { return path }
        }
        throw DumpServiceError.manifestNotFound(manifest, directory)
    }

    /// Reads `manifestEnvironment` and plugins from the project's `Tuist.swift`, looked up like
    /// the macOS configuration loader does.
    private func evaluationOptions(
        rootDirectory: AbsolutePath,
        projectDescription: SwiftModule
    ) async throws -> (ManifestEvaluationOptions, config: (path: AbsolutePath, data: Data)?) {
        let candidates = [
            rootDirectory.appending(components: Constants.tuistDirectoryName, "Config.swift"),
            rootDirectory.appending(component: Constants.tuistManifestFileName),
        ]
        for configPath in candidates {
            guard try await fileSystem.exists(configPath) else { continue }
            if configPath.basename == "Config.swift" {
                AlertController.current.warning(
                    .alert("Tuist/Config.swift is deprecated. Rename Tuist/Config.swift to Tuist.swift at the root.")
                )
            }
            let data = try await evaluator.evaluate(configPath, projectDescription: projectDescription, helpers: [])
            let options = try ManifestEvaluationOptions(
                configData: data,
                configPath: configPath,
                rootDirectory: rootDirectory
            )
            return (options, (configPath, data))
        }
        return (ManifestEvaluationOptions(), nil)
    }

    /// Builds the plugins' helpers, then the project's own helpers, which can import them.
    private func helpers(
        rootDirectory: AbsolutePath,
        options: ManifestEvaluationOptions,
        projectDescription: SwiftModule
    ) async throws -> [SwiftModule] {
        if let url = options.gitPluginURLs.first { throw DumpServiceError.gitPluginUnsupported(url) }
        var pluginHelpers: [SwiftModule] = []
        for pluginPath in options.localPluginPaths {
            let pluginManifestPath = try await locate(.plugin, in: pluginPath)
            let helpersDirectory = pluginPath.appending(component: Constants.helpersDirectoryName)
            guard try await fileSystem.exists(helpersDirectory) else { continue }
            let name = try pluginName(
                from: await evaluator.evaluate(pluginManifestPath, projectDescription: projectDescription, helpers: []),
                manifestPath: pluginManifestPath
            )
            pluginHelpers.append(try await evaluator.helpers(
                name: name,
                directory: helpersDirectory,
                projectDescription: projectDescription,
                dependencies: []
            ))
        }

        let helpersDirectory = rootDirectory.appending(
            components: Constants.tuistDirectoryName, Constants.helpersDirectoryName
        )
        guard try await fileSystem.exists(helpersDirectory) else { return pluginHelpers }
        let projectHelpers = try await evaluator.helpers(
            name: Constants.helpersDirectoryName,
            directory: helpersDirectory,
            projectDescription: projectDescription,
            dependencies: pluginHelpers
        )
        return [projectHelpers] + pluginHelpers
    }
}
