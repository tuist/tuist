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
    /// The environment for a native `swift package resolve` or `update` run directly, including when SwifterPM
    /// is disabled. SwiftPM would send `SWIFTPM_SOURCE_CONTROL_TOKEN` to every binary artifact host, so it is
    /// passed as host-scoped inline netrc, as in SwifterPM's own native resolutions. `request` describes the run's
    /// package and registry settings and is only evaluated when the token is set; when it throws, for example
    /// on arguments SwifterPM does not parse, the settings are unknown and the token is withheld.
    public func nativeResolutionEnvironment(
        _ environment: [String: String],
        request: () async throws -> SwifterPMResolutionRequest
    ) async throws -> [String: String] {
        guard let token = environment["SWIFTPM_SOURCE_CONTROL_TOKEN"], !token.isEmpty else { return environment }
        let parsed: SwifterPMResolutionRequest?
        do {
            parsed = try await request()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            parsed = nil
        }
        return try await Environment.withManifestEnvironment(parsed?.manifestEnvironment) {
            try await HTTPAuthorization.nativeEnvironment(
                environment,
                registryConfig: parsed.map { request in
                    {
                        try await RegistryConfig.loadForNativeResolution(
                            packageDir: request.packageDirectory,
                            configPath: request.registryConfigurationPath,
                            defaultRegistryURL: request.defaultRegistryURL
                        )
                    }
                },
                mayUseRegistries: {
                    guard let parsed else { return true }
                    // A manifest that cannot be evaluated here is native SwiftPM's to report.
                    return (try? await NativeRegistryAuthentication.mayResolveRegistryDependencies(
                        packageDir: parsed.packageDirectory,
                        disableSandbox: parsed.disableSandbox,
                        scmToRegistryTransformation: parsed.scmToRegistryTransformation
                    )) ?? true
                }
            ) ?? environment
        }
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
