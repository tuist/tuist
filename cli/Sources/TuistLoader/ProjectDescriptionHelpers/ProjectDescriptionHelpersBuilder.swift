import FileSystem
import Foundation
import Path
import TuistCore
import TuistEnvironment
import TuistLogging
import TuistProcess
import TuistSupport
import TuistThreadSafe

enum ProjectDescriptionHelpersBuilderError: FatalError, Equatable {
    case failedToPublishCache(destination: AbsolutePath, underlying: Error)

    var description: String {
        switch self {
        case let .failedToPublishCache(destination, underlying):
            return "Failed to publish ProjectDescriptionHelpers cache to \(destination.pathString): \(underlying)"
        }
    }

    var type: ErrorType { .abort }

    static func == (lhs: ProjectDescriptionHelpersBuilderError, rhs: ProjectDescriptionHelpersBuilderError) -> Bool {
        switch (lhs, rhs) {
        case let (.failedToPublishCache(lhsDestination, _), .failedToPublishCache(rhsDestination, _)):
            return lhsDestination == rhsDestination
        }
    }
}

/// This protocol defines the interface to compile a temporary module with the
/// helper files under /Tuist/ProjectDescriptionHelpers that can be imported
/// from any manifest being loaded.
public protocol ProjectDescriptionHelpersBuilding {
    /// Builds all the project description helpers incluing any `projectDescriptionHelperPlugins`.
    ///
    /// Note: Local project description helpers can import plugin helpers.
    /// We build the plugin modules first to allow including them in the local helper modules.
    ///
    /// - Parameters:
    ///   - path: Path to the directory that contains the manifest being loaded.
    ///   - projectDescriptionSearchPaths: Path to the project description module.
    ///   - projectDescriptionHelperPlugins: List of custom project description helper plugins to include and build.
    func build(
        at path: AbsolutePath,
        projectDescriptionSearchPaths: ProjectDescriptionSearchPaths,
        projectDescriptionHelperPlugins: [TuistCore.ProjectDescriptionHelpersPlugin]
    ) async throws -> [ProjectDescriptionHelpersModule]

    /// Builds all the plugin helpers module and returns the location to the built modules.
    ///
    /// Unlike local helper modules, plugins cannot include or depend on local helper modules.
    ///
    /// - Parameters:
    ///   - path: Path to the directory that contains the manifest being loaded.
    ///   - projectDescriptionPath: Path to the project description module.
    ///   - projectDescriptionHelperPlugins: List of custom project description helper plugins to include and build.
    func buildPlugins(
        at path: AbsolutePath,
        projectDescriptionSearchPaths: ProjectDescriptionSearchPaths,
        projectDescriptionHelperPlugins: [ProjectDescriptionHelpersPlugin]
    ) async throws -> [ProjectDescriptionHelpersModule]
}

public final class ProjectDescriptionHelpersBuilder: ProjectDescriptionHelpersBuilding {
    /// A dictionary that keeps in memory the helpers (value of the dictionary) that have been built
    /// in the current process for helpers directories (key of the dictionary)
    private var builtHelpers: ThreadSafe<[AbsolutePath: Task<ProjectDescriptionHelpersModule, any Error>]> = ThreadSafe([:])

    /// Path to the cache directory.
    private let cacheDirectory: AbsolutePath

    /// Instance to locate the helpers directory.
    private let helpersDirectoryLocator: HelpersDirectoryLocating

    /// Project description helpers hasher.
    private let projectDescriptionHelpersHasher: ProjectDescriptionHelpersHashing

    /// Clock for measuring build duration.
    private let clock: Clock
    private let fileSystem: FileSysteming
    private let commandRunner: CommandRunning

    /// The name of the default project description helpers module
    static let defaultHelpersName = "ProjectDescriptionHelpers"

    /// Initializes the builder with its attributes.
    /// - Parameters:
    ///   - projectDescriptionHelpersHasher: Project description helpers hasher.
    ///   - cacheDirectory: Path to the cache directory.
    ///   - helpersDirectoryLocator: Instance to locate the helpers directory.
    ///   - clock: Clock for measuring build duration.
    public init(
        projectDescriptionHelpersHasher: ProjectDescriptionHelpersHashing = ProjectDescriptionHelpersHasher(),
        cacheDirectory: AbsolutePath,
        helpersDirectoryLocator: HelpersDirectoryLocating = HelpersDirectoryLocator(),
        clock: Clock = WallClock(),
        fileSystem: FileSysteming = FileSystem(),
        commandRunner: CommandRunning = CommandRunner()
    ) {
        self.projectDescriptionHelpersHasher = projectDescriptionHelpersHasher
        self.cacheDirectory = cacheDirectory
        self.helpersDirectoryLocator = helpersDirectoryLocator
        self.clock = clock
        self.fileSystem = fileSystem
        self.commandRunner = commandRunner
    }

    public func build(
        at path: AbsolutePath,
        projectDescriptionSearchPaths: ProjectDescriptionSearchPaths,
        projectDescriptionHelperPlugins: [ProjectDescriptionHelpersPlugin]
    ) async throws -> [ProjectDescriptionHelpersModule] {
        let pluginHelpers = try await buildPlugins(
            at: path,
            projectDescriptionSearchPaths: projectDescriptionSearchPaths,
            projectDescriptionHelperPlugins: projectDescriptionHelperPlugins
        )

        let defaultHelpers = try await buildDefaultHelpers(
            in: path,
            projectDescriptionSearchPaths: projectDescriptionSearchPaths,
            customProjectDescriptionHelperModules: pluginHelpers
        )

        guard let builtDefaultHelpers = defaultHelpers else { return pluginHelpers }

        return [builtDefaultHelpers] + pluginHelpers
    }

    public func buildPlugins(
        at _: AbsolutePath,
        projectDescriptionSearchPaths: ProjectDescriptionSearchPaths,
        projectDescriptionHelperPlugins: [ProjectDescriptionHelpersPlugin]
    ) async throws -> [ProjectDescriptionHelpersModule] {
        return try await projectDescriptionHelperPlugins.concurrentMap { plugin in
            try await self.buildHelpers(
                name: plugin.name,
                in: plugin.path,
                projectDescriptionSearchPaths: projectDescriptionSearchPaths
            )
        }
    }

    private func buildDefaultHelpers(
        in path: AbsolutePath,
        projectDescriptionSearchPaths: ProjectDescriptionSearchPaths,
        customProjectDescriptionHelperModules: [ProjectDescriptionHelpersModule]
    ) async throws -> ProjectDescriptionHelpersModule? {
        guard let tuistHelpersDirectory = try await helpersDirectoryLocator.locate(at: path) else { return nil }
        return try await buildHelpers(
            name: Self.defaultHelpersName,
            in: tuistHelpersDirectory,
            projectDescriptionSearchPaths: projectDescriptionSearchPaths,
            customProjectDescriptionHelperModules: customProjectDescriptionHelperModules
        )
    }

    /// Builds the `ProjectDescription` helper with the given name at the given path.
    ///
    /// - Parameters:
    ///   - name: The name of the helper.
    ///   - path: The path for the helper.
    ///   - projectDescriptionSearchPaths: The search paths for `ProjectDescription`.
    ///   - customProjectDescriptionHelperModules: Any extra helper modules that should be included when building the given
    /// helper.
    ///
    /// - Note:
    ///   `customProjectDescriptionHelperModules` should be already built modules without a dependency on this module being built.
    ///
    /// - Throws: An error if unable to build the helper.
    /// - Returns: A built helpers modules.
    private func buildHelpers(
        name: String,
        in path: AbsolutePath,
        projectDescriptionSearchPaths: ProjectDescriptionSearchPaths,
        customProjectDescriptionHelperModules: [ProjectDescriptionHelpersModule] = []
    ) async throws -> ProjectDescriptionHelpersModule {
        let projectDescriptionHelpersModuleTask = builtHelpers.mutate { cache in
            if let cachedTask = cache[path] {
                return cachedTask
            }

            let buildTask = Task {
                let hash = try await projectDescriptionHelpersHasher.hash(helpersDirectory: path)
                let moduleCacheDirectory = cacheDirectory.appending(component: hash)
                let dylibName = "lib\(name).dylib"
                let modulePath = moduleCacheDirectory.appending(component: dylibName)
                let module = ProjectDescriptionHelpersModule(name: name, path: modulePath)

                // If the same helpers directory has been previously compiled, we just return the module, no need to recompile it.
                if try await fileSystem.exists(moduleCacheDirectory) {
                    await fileSystem.markCacheEntryUsed(at: moduleCacheDirectory)
                    return module
                }

                // Compile into a sibling staging directory and atomically
                // publish it to the final cache path with `FileSystem.move`,
                // which is built on top of `rename(2)`. This makes the
                // operation safe across concurrent processes/instances
                // sharing the same cache: a sibling builder either sees no
                // cache directory (and races to compile) or the fully
                // populated final directory, never a half-written one.
                let stagingDirectory = cacheDirectory
                    .appending(component: "\(hash).tmp.\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString)")
                try await fileSystem.makeDirectory(at: stagingDirectory)
                var stagingDirectoryWasPublished = false
                defer {
                    if !stagingDirectoryWasPublished {
                        Task { [fileSystem] in try? await fileSystem.remove(stagingDirectory) }
                    }
                }

                let command = try await createCommand(
                    moduleName: name,
                    directory: path,
                    outputDirectory: stagingDirectory,
                    projectDescriptionSearchPaths: projectDescriptionSearchPaths,
                    customProjectDescriptionHelperModules: customProjectDescriptionHelperModules
                )

                let timer = clock.startTimer()
                try await commandRunner.runAndPrint(
                    arguments: command,
                    environment: Environment.current.manifestLoadingVariables
                )
                let duration = timer.stop()
                let time = String(format: "%.3f", duration)
                Logger.current.debug("Built \(name) in (\(time)s)")

                // Atomically publish the staged compilation. If the move
                // fails but the destination now exists, another process
                // already published the same cache entry — we lost the race
                // and can safely fall back to the published directory.
                do {
                    try await fileSystem.move(from: stagingDirectory, to: moduleCacheDirectory)
                    stagingDirectoryWasPublished = true
                } catch {
                    if try await fileSystem.exists(moduleCacheDirectory) { return module }
                    throw ProjectDescriptionHelpersBuilderError.failedToPublishCache(
                        destination: moduleCacheDirectory,
                        underlying: error
                    )
                }

                return module
            }

            cache[path] = buildTask

            return buildTask
        }

        return try await projectDescriptionHelpersModuleTask.value
    }

    private func createCommand(
        moduleName: String,
        directory: AbsolutePath,
        outputDirectory: AbsolutePath,
        projectDescriptionSearchPaths: ProjectDescriptionSearchPaths,
        customProjectDescriptionHelperModules: [ProjectDescriptionHelpersModule] = []
    ) async throws -> [String] {
        let files = try await fileSystem.glob(directory: directory, include: ["**/*.swift"]).collect()

        var command: [String] = [
            "/usr/bin/xcrun", "swiftc",
            "-module-name", moduleName,
            // Without it the driver runs one frontend job per file, one at a time, and every job parses
            // all the files again, so compile time grows with the square of the file count: 458 helper
            // files took 24.5s on an 8-core Mac, and 1.1s as a single whole-module job.
            "-wmo",
            "-emit-module",
            "-emit-module-path", outputDirectory.appending(component: "\(moduleName).swiftmodule").pathString,
            "-parse-as-library",
            "-emit-library",
            "-suppress-warnings",
        ] + projectDescriptionSearchPaths.includeSearchPaths.flatMap { ["-I", $0.pathString] } + [
            "-L", projectDescriptionSearchPaths.librarySearchPath.pathString,
            "-F", projectDescriptionSearchPaths.frameworkSearchPath.pathString,
            "-working-directory", outputDirectory.pathString,
        ]

        let helperModuleCommands = customProjectDescriptionHelperModules
            .flatMap { [
                "-I", $0.path.parentDirectory.pathString,
                "-L", $0.path.parentDirectory.pathString,
                "-F", $0.path.parentDirectory.pathString,
                "-l\($0.name)",
            ] }

        command.append(contentsOf: helperModuleCommands)

        if projectDescriptionSearchPaths.path.extension == "dylib" {
            command.append(contentsOf: ["-lProjectDescription"])
        } else {
            command.append(contentsOf: ["-framework", "ProjectDescription"])
        }

        command.append(contentsOf: files.map(\.pathString))
        return command
    }
}

#if DEBUG
    public final class MockProjectDescriptionHelpersBuilder: ProjectDescriptionHelpersBuilding {
        public init() {}

        public var buildStub: (
            AbsolutePath, ProjectDescriptionSearchPaths, [ProjectDescriptionHelpersPlugin]
        ) -> [ProjectDescriptionHelpersModule] = { _, _, _ in [] }
        public func build(
            at path: AbsolutePath,
            projectDescriptionSearchPaths: ProjectDescriptionSearchPaths,
            projectDescriptionHelperPlugins: [ProjectDescriptionHelpersPlugin]
        ) throws -> [ProjectDescriptionHelpersModule] {
            buildStub(path, projectDescriptionSearchPaths, projectDescriptionHelperPlugins)
        }

        public var buildPluginsStub: (
            AbsolutePath, ProjectDescriptionSearchPaths, [ProjectDescriptionHelpersPlugin]
        ) -> [ProjectDescriptionHelpersModule] = { _, _, _ in [] }
        public func buildPlugins(
            at path: AbsolutePath,
            projectDescriptionSearchPaths: ProjectDescriptionSearchPaths,
            projectDescriptionHelperPlugins: [ProjectDescriptionHelpersPlugin]
        ) throws -> [ProjectDescriptionHelpersModule] {
            buildPluginsStub(path, projectDescriptionSearchPaths, projectDescriptionHelperPlugins)
        }
    }
#endif
