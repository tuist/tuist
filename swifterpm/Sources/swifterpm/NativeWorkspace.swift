import Foundation

/// Native SwiftPM owns mutable working copies, never aliases into the shared source cache.
/// Keep preparation and the process under the same scratch lock; source restoration takes
/// that lock separately after the native process has finished.
enum NativeWorkspace {
    static func prepare(scratchDir: URL) async throws -> Set<String> {
        var ownedCheckouts = Set<String>()
        let checkouts = scratchDir.appendingPathComponent("checkouts")
        if try await fileSystem.exists(checkouts.absolutePath) {
            for checkout in try await fileSystem.contentsOfDirectory(at: checkouts) {
                if fileSystem.isSymlink(checkout) {
                    if fileSystem.existsIncludingSymlinks(checkout.appendingPathComponent(".git")) {
                        try await fileSystem.removePath(checkout)
                    } else {
                        try await privatize(checkout)
                    }
                    ownedCheckouts.insert(checkout.lastPathComponent)
                }
            }
        }
        let artifacts = scratchDir.appendingPathComponent("artifacts")
        if try await fileSystem.exists(artifacts.absolutePath) {
            for package in try await fileSystem.contentsOfDirectory(at: artifacts)
                where fileSystem.isDirectoryAndNotSymlink(package)
            {
                for artifact in try await fileSystem.contentsOfDirectory(at: package)
                    where fileSystem.isSymlink(artifact)
                {
                    try await privatize(artifact)
                }
            }
        }
        return ownedCheckouts
    }

    private static func privatize(_ link: URL) async throws {
        let source = link.resolvingSymlinksInPath()
        guard try await fileSystem.exists(source.absolutePath) else {
            try await fileSystem.removePath(link)
            return
        }
        let staging = try await fileSystem.temporaryDirectory(in: link.deletingLastPathComponent())
        do {
            try await fileSystem.removePath(staging)
            try await fileSystem.copyPrivately(source: source, destination: staging)
            try await fileSystem.replaceWithStagedItem(source: staging, destination: link)
        } catch {
            try? await fileSystem.removePath(staging)
            throw error
        }
    }
}

extension SwifterPM {
    /// The environment variables SwiftPM reads credentials from. Evaluating a manifest needs none of them, and a
    /// dependency's manifest must not read them, so manifest dumps run without them.
    public static let credentialVariables = Set(NativeRegistryAuthentication.credentialVariables)

    /// The credentials for a native `swift package resolve` or `update` started directly, including when SwifterPM is
    /// disabled, prepared as SwifterPM's own native resolutions prepare them. SwiftPM evaluates every manifest, a
    /// dependency's included, with the environment it runs in and would send `SWIFTPM_SOURCE_CONTROL_TOKEN` to every
    /// binary artifact host, so the returned environment never holds that token or `SWIFTPM_NETRC_DATA`. When
    /// `netrcFile` is set, run SwiftPM with `runNativeSwiftPackage`, which hands it over as a private netrc file, and
    /// with `netrcArguments` in place of the caller's netrc and keychain flags. `request` describes the run's netrc and
    /// registry settings and is only evaluated when a credential is set; when it throws, for example on arguments
    /// SwifterPM does not parse, the settings are unknown and both are withheld with a warning.
    public func nativeResolutionCredentials(
        _ environment: [String: String],
        request: () async throws -> SwifterPMResolutionRequest
    ) async throws -> SwifterPMNativeCredentials {
        let environment = Environment.normalized(environment)
        let hasCredential = ["SWIFTPM_SOURCE_CONTROL_TOKEN", "SWIFTPM_NETRC_DATA"].contains { !(environment[$0] ?? "").isEmpty }
        guard hasCredential else { return SwifterPMNativeCredentials(environment: environment) }
        let parsed: SwifterPMResolutionRequest?
        do {
            parsed = try await request()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            parsed = nil
        }
        guard let parsed else {
            let credentials = HTTPAuthorization.nativeCredentials(
                environment: environment, netrc: .empty, registryHosts: nil, supportsEnvironmentCredentials: true
            )
            return SwifterPMNativeCredentials(environment: credentials.environment)
        }
        let netrc = try await Netrc.resolve(parsed.netrc, environment: environment)
        let version = try await SystemProcess.run("swift", ["--version"], customEnvironment: environment).stdoutString
        let supportsEnvironmentCredentials = NativeRegistryAuthentication.supportsEnvironmentCredentials(version)
        // As in SwifterPM's own native resolutions: unreadable registry settings are unknown, so credentials are withheld.
        var registryHosts: [String]? = []
        if supportsEnvironmentCredentials {
            do {
                registryHosts = try await Environment.$values.withValue(environment) {
                    try await RegistryConfig.loadForNativeResolution(
                        packageDir: parsed.packageDirectory,
                        configPath: parsed.registryConfigurationPath,
                        defaultRegistryURL: parsed.defaultRegistryURL
                    ).registryURLs.compactMap(\.host)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                registryHosts = nil
            }
        }
        let credentials = HTTPAuthorization.nativeCredentials(
            environment: environment, netrc: netrc, registryHosts: registryHosts,
            supportsEnvironmentCredentials: supportsEnvironmentCredentials
        )
        return SwifterPMNativeCredentials(
            environment: credentials.environment, netrcFile: credentials.netrcFile, netrcArguments: credentials.netrcArguments
        )
    }

    /// Runs `swift <arguments>`, such as `package ... resolve`, with `netrcFile` as its `--netrc-file`. The contents
    /// reach a private file only through standard input, and the file is removed when SwiftPM exits, fails, or is
    /// interrupted, even by a signal to this process's group.
    public func runNativeSwiftPackage(
        arguments: [String], environment: [String: String], netrcFile: String, printOutput: Bool
    ) async throws {
        try await SystemProcess.run(
            "/bin/sh",
            ["-c", NativeRegistryAuthentication.credentialOwnerScript, "swifterpm-netrc", "swift"] + arguments,
            customEnvironment: environment,
            input: netrcFile,
            gracefulShutdown: true,
            forwardOutput: printOutput
        )
    }

    /// Use when delegating directly to native SwiftPM, including when SwifterPM is disabled.
    public func withNativeWorkspace<T>(
        packageDirectory: URL,
        scratchDirectory: URL? = nil,
        operation: () async throws -> T
    ) async throws -> T {
        let scratch = scratchDirectory ?? packageDirectory.appendingPathComponent(".build")
        let lock = try await PathLock.acquire(at: scratch.appendingPathComponent(".swifterpm.lock"))
        defer { withExtendedLifetime(lock) {} }
        _ = try await NativeWorkspace.prepare(scratchDir: scratch)
        return try await operation()
    }
}

/// See `SwifterPM.nativeResolutionCredentials`.
public struct SwifterPMNativeCredentials: Equatable, Sendable {
    public var environment: [String: String]
    /// The private netrc file's contents; when set, run SwiftPM with `SwifterPM.runNativeSwiftPackage`.
    public var netrcFile: String?
    /// The netrc and keychain flags that replace the caller's; nil keeps them.
    public var netrcArguments: [String]?

    public init(environment: [String: String], netrcFile: String? = nil, netrcArguments: [String]? = nil) {
        self.environment = environment
        self.netrcFile = netrcFile
        self.netrcArguments = netrcArguments
    }
}
