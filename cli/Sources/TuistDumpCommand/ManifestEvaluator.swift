import Crypto
import FileSystem
import Foundation
import Path
import TuistCoreCache
import TuistEnvironment
import TuistLogging
import TuistProcess
import TuistSupport

/// A Swift library module that manifests link: ProjectDescription or a helpers module.
struct SwiftModule: Equatable {
    let name: String
    let directory: AbsolutePath

    var arguments: [String] {
        ["-I", directory.pathString, "-L", directory.pathString, "-l\(name)"]
    }
}

/// Evaluates manifests with the Swift toolchain on `PATH` outside macOS.
///
/// Swift on Linux has no stable ABI or module format across compiler versions, so Tuist can't ship
/// a prebuilt ProjectDescription. It compiles the embedded sources once per toolchain instead and
/// caches the library, like the helpers, in the ProjectDescriptionHelpers cache.
struct ManifestEvaluator {
    static let startToken = "TUIST_MANIFEST_START"
    static let endToken = "TUIST_MANIFEST_END"

    /// The flags every cached library is built with. They are part of the ProjectDescription cache
    /// key, which helpers' keys include, so changing them rebuilds what older Tuist versions cached.
    /// Add any new build flag here, not to `compileLibrary`, or caches built without it are reused.
    private static let libraryFlags = [
        "-parse-as-library", "-emit-library", "-emit-module", "-suppress-warnings",
    ]
    private static let projectDescriptionFlags = ["-swift-version", "5"]

    private let fileSystem: FileSysteming
    private let commandRunner: CommandRunning
    private let cacheDirectoriesProvider: CacheDirectoriesProviding

    init(
        fileSystem: FileSysteming = FileSystem(),
        commandRunner: CommandRunning = CommandRunner(),
        cacheDirectoriesProvider: CacheDirectoriesProviding = CacheDirectoriesProvider()
    ) {
        self.fileSystem = fileSystem
        self.commandRunner = commandRunner
        self.cacheDirectoriesProvider = cacheDirectoriesProvider
    }

    func projectDescription() async throws -> SwiftModule {
        let toolchainVersion = try await swiftVersion()
        var hasher = SHA256()
        hasher.update(data: Data(toolchainVersion.utf8))
        hasher.update(data: Data((Self.libraryFlags + Self.projectDescriptionFlags).joined(separator: " ").utf8))
        for file in ProjectDescriptionSources.files {
            hasher.update(data: Data(file.name.utf8))
            hasher.update(data: file.contents)
        }
        return try await cachedModule(name: "ProjectDescription", hash: hasher.finalize()) { outputDirectory in
            let sourcesDirectory = outputDirectory.appending(component: "Sources")
            try await fileSystem.makeDirectory(at: sourcesDirectory)
            var sourcePaths: [String] = []
            for file in ProjectDescriptionSources.files {
                let sourcePath = sourcesDirectory.appending(component: file.name)
                try Data(file.contents).write(to: URL(fileURLWithPath: sourcePath.pathString))
                sourcePaths.append(sourcePath.pathString)
            }
            try await compileLibrary(
                name: "ProjectDescription",
                outputDirectory: outputDirectory,
                arguments: Self.projectDescriptionFlags + sourcePaths
            )
        }
    }

    /// Builds the helpers in `directory` into a module named `name`, linking `dependencies`.
    func helpers(
        name: String,
        directory: AbsolutePath,
        projectDescription: SwiftModule,
        dependencies: [SwiftModule]
    ) async throws -> SwiftModule {
        let sourcePaths = try await fileSystem.glob(directory: directory, include: ["**/*.swift"]).collect()
            .sorted()
        var hasher = SHA256()
        for module in [projectDescription] + dependencies {
            hasher.update(data: Data(module.directory.pathString.utf8))
        }
        for sourcePath in sourcePaths {
            hasher.update(data: Data(sourcePath.relative(to: directory).pathString.utf8))
            hasher.update(data: try Data(contentsOf: URL(fileURLWithPath: sourcePath.pathString)))
        }
        return try await cachedModule(name: name, hash: hasher.finalize()) { outputDirectory in
            try await compileLibrary(
                name: name,
                outputDirectory: outputDirectory,
                arguments: ([projectDescription] + dependencies).flatMap(\.arguments) + sourcePaths.map(\.pathString)
            )
        }
    }

    /// Runs the manifest and returns the JSON it prints between the manifest tokens.
    func evaluate(
        _ manifestPath: AbsolutePath,
        projectDescription: SwiftModule,
        helpers: [SwiftModule]
    ) async throws -> Data {
        let modules = [projectDescription] + helpers
        let workingDirectory = try await Environment.current.currentWorkingDirectory()
        var environment = toolchainEnvironment()
        #if os(Windows)
            let temporary = try TemporaryDirectory(removeTreeOnDeinit: true)
            defer { withExtendedLifetime(temporary) {} }
            let executable = temporary.path.appending(component: "manifest.exe")
            try await commandRunner.runAndWait(
                arguments: ["swiftc", "-suppress-warnings"] + modules.flatMap(\.arguments)
                    + [manifestPath.pathString, "-o", executable.pathString],
                environment: environment,
                workingDirectory: workingDirectory
            )
            environment["PATH"] = (modules.map(\.directory.pathString) + [environment["PATH"] ?? ""]).joined(separator: ";")
            let arguments = [executable.pathString, "--tuist-dump"]
        #else
            let arguments = ["swift", "-suppress-warnings"] + modules.flatMap(\.arguments) + [
                manifestPath.pathString,
                "--tuist-dump",
            ]
        #endif
        let output = try await commandRunner.capture(
            arguments: arguments,
            environment: environment,
            workingDirectory: workingDirectory
        )
        guard let start = output.range(of: Self.startToken, options: .literal),
              let end = output.range(of: Self.endToken, options: [.literal, .backwards]),
              start.upperBound <= end.lowerBound
        else { throw DumpServiceError.manifestOutputMissing(manifestPath) }

        let preManifestLogs = output[..<start.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let postManifestLogs = output[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !preManifestLogs.isEmpty { Logger.current.notice("\(manifestPath.pathString): \(preManifestLogs)") }
        if !postManifestLogs.isEmpty { Logger.current.notice("\(manifestPath.pathString): \(postManifestLogs)") }
        return Data(output[start.upperBound ..< end.lowerBound].utf8)
    }

    // MARK: - Private

    private func swiftVersion() async throws -> String {
        do {
            return try await commandRunner.capture(arguments: ["swiftc", "--version"], environment: toolchainEnvironment())
        } catch {
            throw DumpServiceError.swiftToolchainUnavailable("\(error)")
        }
    }

    /// The manifest environment, plus what the toolchain needs to find itself and its tools: `PATH`
    /// for the linker, `HOME` and `SWIFTLY_*` for swiftly's proxies, and Windows installation
    /// directories for Visual Studio discovery and the Universal C Runtime headers.
    private func toolchainEnvironment() -> [String: String] {
        let toolchainVariables = Environment.current.variables.filter { key, _ in
            #if os(Windows)
                if [
                    "SYSTEMROOT", "SYSTEMDRIVE", "WINDIR", "TEMP", "TMP", "USERPROFILE", "LOCALAPPDATA",
                    "PROGRAMDATA", "PROGRAMFILES", "PROGRAMFILES(X86)", "PROGRAMW6432",
                    "SDKROOT", "LIB", "INCLUDE", "VCTOOLSINSTALLDIR", "VCINSTALLDIR", "VSINSTALLDIR",
                    "WINDOWSSDKDIR", "WINDOWSSDKVERSION", "UNIVERSALCRTSDKDIR", "UCRTVERSION",
                ].contains(key) { return true }
            #endif
            return key == "PATH" || key == "HOME" || key.hasPrefix("SWIFTLY_")
        }
        return Environment.current.manifestLoadingVariables.merging(toolchainVariables, uniquingKeysWith: { $1 })
    }

    private func compileLibrary(name: String, outputDirectory: AbsolutePath, arguments: [String]) async throws {
        #if os(Windows)
            let library = "\(name).dll"
        #else
            let library = "lib\(name).so"
        #endif
        try await commandRunner.runAndWait(
            arguments: [
                "swiftc",
                "-module-name", name,
                "-emit-module-path", outputDirectory.appending(component: "\(name).swiftmodule").pathString,
                "-o", outputDirectory.appending(component: library).pathString,
                "-working-directory", outputDirectory.pathString,
            ] + Self.libraryFlags + arguments,
            environment: toolchainEnvironment()
        )
    }

    /// Returns the cached module for `hash`, building it into a staging directory that is then
    /// renamed into place, so concurrent processes sharing the cache never see a partial module.
    private func cachedModule(
        name: String,
        hash: SHA256.Digest,
        build: (AbsolutePath) async throws -> Void
    ) async throws -> SwiftModule {
        let cacheDirectory = try cacheDirectoriesProvider.cacheDirectory(for: .projectDescriptionHelpers)
        #if os(Windows)
            let platform = "windows"
        #else
            let platform = "linux"
        #endif
        let key = "\(platform)-\(name)-\(hash.map { String(format: "%02x", $0) }.joined())"
        let module = SwiftModule(name: name, directory: cacheDirectory.appending(component: key))
        if try await fileSystem.exists(module.directory) {
            await fileSystem.markCacheEntryUsed(at: module.directory)
            return module
        }

        let stagingDirectory = cacheDirectory.appending(
            component: "\(key).tmp.\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString)"
        )
        try await fileSystem.makeDirectory(at: stagingDirectory)
        do {
            try await build(stagingDirectory)
            try await fileSystem.move(from: stagingDirectory, to: module.directory)
        } catch {
            try? await fileSystem.remove(stagingDirectory)
            // Another process may have published the same module first.
            if try await fileSystem.exists(module.directory) { return module }
            throw error
        }
        return module
    }
}
