import FileSystem
import Foundation
import Mockable
import Path
import SwifterPMCore
import TSCUtility
import TuistConstants
import TuistEnvironment
import TuistLogging
import TuistProcess

/// Protocol that defines an interface to interact with the Swift Package Manager.
@Mockable
public protocol SwiftPackageManagerControlling {
    /// Resolves package dependencies.
    /// - Parameters:
    ///   - path: Directory where the `Package.swift` is defined.
    ///   - arguments: Additional arguments for `swift package resolve`.
    ///   - printOutput: When true it prints the Swift Package Manager's output.
    func resolve(at path: AbsolutePath, arguments: [String], printOutput: Bool) async throws

    /// Updates package dependencies.
    /// - Parameters:
    ///   - path: Directory where the `Package.swift` is defined.
    ///   - arguments: Additional arguments for `swift package update`.
    ///   - printOutput: When true it prints the Swift Package Manager's output.
    func update(at path: AbsolutePath, arguments: [String], printOutput: Bool) async throws

    /// Gets the tools version of the package at the given path
    /// - Parameter path: Directory where the `Package.swift` is defined.
    /// - Returns: Version of tools.
    func getToolsVersion(at path: AbsolutePath) async throws -> Version

    /// Sets tools version of package to the given value.
    /// - Parameter path: Directory where the `Package.swift` is defined.
    /// - Parameter version: Version of tools. When `nil` then the environment’s version will be set.
    func setToolsVersion(at path: AbsolutePath, to version: Version) async throws

    /// Builds a release binary containing release binaries compatible with arm64 and x86.
    /// - Parameters:
    ///     - packagePath: Directory where the `Package.swift` is defined.
    ///     - product: Name of the product to be built.
    ///     - buildPath: Directory where the intermediary build products should be saved.
    ///     - outputPath: Directory where the fat binaries should be saved to.
    func buildFatReleaseBinary(
        packagePath: AbsolutePath,
        product: String,
        buildPath: AbsolutePath,
        outputPath: AbsolutePath
    ) async throws

    /// Logs in to the package registry
    /// - Parameters:
    ///     - token: Token to log in with.
    ///     - registryURL: The URL of the registry to use for logging in.
    func packageRegistryLogin(
        token: String,
        registryURL: Foundation.URL
    ) async throws

    /// Log out of the package registry
    /// - Parameters:
    ///     - registryURL: The URL of the registry to log out of.
    func packageRegistryLogout(
        registryURL: Foundation.URL
    ) async throws

    /// Whether restoring the package would drop prebuilts that its workspace state records, because they were built
    /// by another toolchain, for another pinned version, or are no longer extracted. Projects generated from that state
    /// link prebuilts the compiler cannot import.
    /// - Parameters:
    ///     - path: Directory where the `Package.swift` is defined.
    ///     - scratchDirectory: The Swift Package Manager scratch directory of the package.
    func recordsOutdatedPrebuilts(at path: AbsolutePath, scratchDirectory: AbsolutePath) async throws -> Bool
}

protocol SwifterPMResolving: Sendable {
    func resolveDependencies(_ request: SwifterPMResolutionRequest) async throws
    func updateDependencies(_ request: SwifterPMResolutionRequest) async throws
    func runNativeSwiftPackage(
        arguments: [String], environment: [String: String], netrcFile: String, printOutput: Bool
    ) async throws
}

extension SwifterPM: SwifterPMResolving {
    func resolveDependencies(_ request: SwifterPMResolutionRequest) async throws {
        _ = try await SwifterPM.withDebugHandler({ Logger.current.debug("\($0)") }) {
            try await resolve(request)
        }
    }

    func updateDependencies(_ request: SwifterPMResolutionRequest) async throws {
        _ = try await SwifterPM.withDebugHandler({ Logger.current.debug("\($0)") }) {
            try await update(request)
        }
    }
}

public enum SwiftPackageManagerControllerError: FatalError, Equatable {
    case unexpectedSwifterPMCommand(String)

    public var type: ErrorType {
        .abort
    }

    public var description: String {
        switch self {
        case let .unexpectedSwifterPMCommand(command):
            return "Expected SwifterPM to parse a \(command) command."
        }
    }
}

public struct SwiftPackageManagerController: SwiftPackageManagerControlling {
    private let fileSystem: FileSysteming
    private let commandRunner: () -> CommandRunning
    private let swifterPM: SwifterPMResolving
    private let environmentVariables: @Sendable () -> [String: String]

    public init() {
        self.init(
            fileSystem: FileSystem(),
            commandRunner: { CommandRunner() },
            swifterPM: SwifterPM()
        )
    }

    init(
        fileSystem: FileSysteming,
        commandRunner: @escaping () -> CommandRunning,
        swifterPM: SwifterPMResolving = SwifterPM(),
        environmentVariables: @escaping @Sendable () -> [String: String] = { Environment.current.variables }
    ) {
        self.fileSystem = fileSystem
        self.commandRunner = commandRunner
        self.swifterPM = swifterPM
        self.environmentVariables = environmentVariables
    }

    public func resolve(at path: AbsolutePath, arguments: [String], printOutput: Bool) async throws {
        if swifterPMIsEnabled {
            let request = try await swifterPMRequest(
                command: "resolve",
                packagePath: path,
                arguments: arguments,
                printOutput: printOutput
            )
            try await swifterPM.resolveDependencies(request)
            return
        }

        try await runNative(command: "resolve", packagePath: path, arguments: arguments, printOutput: printOutput)
    }

    public func update(at path: AbsolutePath, arguments: [String], printOutput: Bool) async throws {
        if swifterPMIsEnabled {
            let request = try await swifterPMRequest(
                command: "update",
                packagePath: path,
                arguments: arguments,
                printOutput: printOutput
            )
            try await swifterPM.updateDependencies(request)
            return
        }

        try await runNative(command: "update", packagePath: path, arguments: arguments, printOutput: printOutput)
    }

    public func setToolsVersion(at path: AbsolutePath, to version: Version) async throws {
        let extraArguments = ["tools-version", "--set", "\(version.major).\(version.minor)"]

        let command = buildSwiftPackageCommand(packagePath: path, extraArguments: extraArguments)

        try await commandRunner().runAndWait(arguments: command)
    }

    public func getToolsVersion(at path: AbsolutePath) async throws -> Version {
        let extraArguments = ["tools-version"]

        let command = buildSwiftPackageCommand(packagePath: path, extraArguments: extraArguments)

        let rawVersion = try await commandRunner().capture(arguments: command).trimmingCharacters(in: .whitespacesAndNewlines)
        return try Version(versionString: rawVersion)
    }

    public func buildFatReleaseBinary(
        packagePath: AbsolutePath,
        product: String,
        buildPath: AbsolutePath,
        outputPath: AbsolutePath
    ) async throws {
        let buildCommand: [String] = [
            "swift", "build",
            "--configuration", "release",
            "--disable-sandbox",
            "--package-path", packagePath.pathString,
            "--product", product,
            "--build-path", buildPath.pathString,
            "--triple",
        ]

        let arm64Target = "arm64-apple-macosx"
        let x64Target = "x86_64-apple-macosx"
        try await commandRunner().runAndWait(
            arguments:
            buildCommand + [
                arm64Target,
            ]
        )
        try await commandRunner().runAndWait(
            arguments:
            buildCommand + [
                x64Target,
            ]
        )

        if try await !fileSystem.exists(outputPath) {
            try await fileSystem.makeDirectory(at: outputPath)
        }

        try await commandRunner().runAndWait(arguments: [
            "lipo", "-create", "-output", outputPath.appending(component: product).pathString,
            buildPath.appending(components: arm64Target, "release", product).pathString,
            buildPath.appending(components: x64Target, "release", product).pathString,
        ])
    }

    public func packageRegistryLogin(
        token: String,
        registryURL: Foundation.URL
    ) async throws {
        _ = try await commandRunner().run(
            arguments: [
                "/usr/bin/swift",
                "package-registry",
                "login",
                registryURL.appending(path: "login").absoluteString,
                "--token",
                token,
                "--no-confirm",
            ]
        )
        .concatenatedString()
    }

    public func packageRegistryLogout(
        registryURL: Foundation.URL
    ) async throws {
        _ = try await commandRunner().run(
            arguments: [
                "/usr/bin/swift",
                "package-registry",
                "logout",
                registryURL.appending(path: "logout").absoluteString,
            ]
        )
        .concatenatedString()
    }

    public func recordsOutdatedPrebuilts(at path: AbsolutePath, scratchDirectory: AbsolutePath) async throws -> Bool {
        try await SwifterPM().recordsOutdatedPrebuilts(
            packageDirectory: URL(fileURLWithPath: path.pathString),
            scratchDirectory: URL(fileURLWithPath: scratchDirectory.pathString)
        )
    }

    // MARK: - Helpers

    private func buildSwiftPackageCommand(packagePath: AbsolutePath, extraArguments: [String]) -> [String] {
        [
            "swift",
            "package",
            "--package-path",
            packagePath.pathString,
        ]
            + extraArguments
    }

    private func buildResolveOrUpdateCommand(packagePath: AbsolutePath, extraArguments: [String]) async throws -> [String] {
        buildSwiftPackageCommand(packagePath: packagePath, extraArguments: extraArguments)
    }

    private func nativeWorkspaceDirectories(
        packagePath: AbsolutePath, arguments: [String]
    ) async throws -> (package: Foundation.URL, scratch: Foundation.URL?) {
        let cwd = try await fileSystem.currentWorkingDirectory()
        var package = Foundation.URL(fileURLWithPath: packagePath.pathString, isDirectory: true)
        var scratch: Foundation.URL?
        var index = 0
        while index < arguments.count {
            let parts = arguments[index].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if ["--package-path", "--scratch-path", "--build-path"].contains(parts[0]) {
                let value: String
                if parts.count == 2 {
                    value = parts[1]
                } else if index + 1 < arguments.count {
                    index += 1
                    value = arguments[index]
                } else {
                    break
                }
                // Syntactically, like SwiftPM's `AbsolutePath(argument:)`. `standardizedFileURL` would also drop a
                // leading `/private`, so SwifterPM would record another spelling of the directory than Tuist uses.
                let url = Foundation.URL(fileURLWithPath: try AbsolutePath(validating: value, relativeTo: cwd).pathString)
                if parts[0] == "--package-path" { package = url } else { scratch = url }
            }
            index += 1
        }
        return (package, scratch)
    }

    /// Runs native `swift package resolve` or `update`. SwiftPM evaluates dependency manifests with its own environment
    /// and sends `SWIFTPM_SOURCE_CONTROL_TOKEN` to every binary artifact host, so SwifterPM keeps credentials out of
    /// that environment and hands them over as a private, host-scoped netrc file, whose flags replace the caller's.
    private func runNative(command: String, packagePath: AbsolutePath, arguments: [String], printOutput: Bool) async throws {
        let directories = try await nativeWorkspaceDirectories(packagePath: packagePath, arguments: arguments)
        let credentials = try await SwifterPM().nativeResolutionCredentials(resolutionEnvironment ?? environmentVariables()) {
            try await swifterPMRequest(command: command, packagePath: packagePath, arguments: arguments, printOutput: false)
        }
        let arguments = credentials.netrcArguments.map { arguments.removingNetrcArguments + $0 } ?? arguments
        let swiftCommand = try await buildResolveOrUpdateCommand(packagePath: packagePath, extraArguments: arguments + [command])
        try await SwifterPM().withNativeWorkspace(
            packageDirectory: directories.package, scratchDirectory: directories.scratch
        ) {
            if let netrcFile = credentials.netrcFile {
                try await swifterPM.runNativeSwiftPackage(
                    arguments: Array(swiftCommand.dropFirst()), environment: credentials.environment,
                    netrcFile: netrcFile, printOutput: printOutput
                )
            } else if printOutput {
                try await commandRunner().runAndPrint(arguments: swiftCommand, environment: credentials.environment)
            } else {
                try await commandRunner().runAndWait(arguments: swiftCommand, environment: credentials.environment)
            }
        }
    }

    private var swifterPMIsEnabled: Bool {
        !Environment(variables: environmentVariables()).isVariableFalsy(Constants.EnvironmentVariables.useSwifterPM)
    }

    private func swifterPMRequest(
        command: String,
        packagePath: AbsolutePath,
        arguments: [String],
        printOutput: Bool
    ) async throws -> SwifterPMResolutionRequest {
        let parserArguments = swifterPMArguments(
            command: command,
            packagePath: packagePath,
            arguments: arguments
        )
        let parsedCommand = try await SwifterPMCommandParser.parse(parserArguments)

        var request: SwifterPMResolutionRequest
        switch (command, parsedCommand) {
        case let ("resolve", .resolve(parsedRequest)),
             let ("update", .update(parsedRequest)):
            request = parsedRequest
        default:
            throw SwiftPackageManagerControllerError.unexpectedSwifterPMCommand(command)
        }

        request.quiet = request.quiet || !printOutput
        request.manifestEnvironment = manifestEnvironment
        request.resolutionEnvironment = resolutionEnvironment
        request.cacheMaxBytes = environmentVariables()[Constants.EnvironmentVariables.dependenciesCacheMaxBytes]
            .flatMap { Int($0) }
        return request
    }

    private var manifestEnvironment: [String: String]? {
        PackageManifestEnvironment.filtered(environmentVariables())
    }

    private var resolutionEnvironment: [String: String]? {
        PackageManifestEnvironment.filtered(environmentVariables(), forDependencyResolution: true)
    }

    private func swifterPMArguments(command: String, packagePath: AbsolutePath, arguments: [String]) -> [String] {
        var parserArguments = arguments
        if !parserArguments.containsPackagePathArgument {
            parserArguments = ["--package-path", packagePath.pathString] + parserArguments
        }
        return parserArguments + [command]
    }
}

extension [String] {
    fileprivate var removingNetrcArguments: [String] {
        var result: [String] = []
        var index = startIndex
        while index < endIndex {
            let argument = self[index]
            if argument == "--netrc-file" {
                index += 2
                continue
            }
            if !argument.hasPrefix("--netrc-file="),
               !["--netrc", "--enable-netrc", "--disable-netrc", "--enable-keychain", "--disable-keychain"].contains(argument)
            {
                result.append(argument)
            }
            index += 1
        }
        return result
    }

    fileprivate var containsPackagePathArgument: Bool {
        contains { argument in
            argument == "--package-path" || argument.hasPrefix("--package-path=")
        }
    }
}
