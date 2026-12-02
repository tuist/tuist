import Foundation

public enum SCMToRegistryTransformation: Equatable, Sendable {
    case disabled
    case useRegistryIdentityForSCM
    case replaceSCMWithRegistry
}

public enum SwifterPMCachedDirectoryMaterialization: String, CaseIterable, Equatable, Sendable {
    case automatic
    case copy
    case symlink
}

public struct SwifterPMResolvedPin: Equatable, Sendable {
    public let identity: String
    public let kind: String
    public let location: String
    public let branch: String?
    public let revision: String?
    public let version: String?
    /// The SCM URL the pin was originally declared as before
    /// `--replace-scm-with-registry` mapped it to a registry identity, when
    /// applicable. Present so embedders can correlate registry pins back to
    /// the manifest URL without re-querying the registry.
    public let originalLocation: String?
}

public struct SwifterPMResolutionResult: Sendable {
    public let originHash: String?
    public let pins: [SwifterPMResolvedPin]
}

public struct SwifterPMResolutionRequest: Sendable {
    public var packageDirectory: URL
    public var cacheDirectory: URL?
    public var scratchDirectory: URL?
    public var registryConfigurationPath: URL?
    public var defaultRegistryURL: String?
    public var netrc: SwifterPMNetrcConfiguration
    public var disableSandbox: Bool
    public var forceResolvedVersions: Bool
    public var skipUpdate: Bool
    public var writeResolvedFile: Bool
    public var restorePackage: Bool
    public var disablePackageInfoCache: Bool
    public var packageInfoCacheDirectory: URL?
    public var scmToRegistryTransformation: SCMToRegistryTransformation
    public var cachedDirectoryMaterialization: SwifterPMCachedDirectoryMaterialization?
    public var manifestEnvironment: [String: String]?
    /// The environment for native resolution that can fetch dependencies. When omitted, it uses `manifestEnvironment`.
    /// Warm lockfile validation always uses `manifestEnvironment`, matching cached manifest evaluation.
    public var resolutionEnvironment: [String: String]?
    public var quiet: Bool
    /// The byte budget of the shared cache, enforced after every successful run by evicting
    /// least recently used entries. When nil, only the 30-day retention bounds it.
    public var cacheMaxBytes: Int?

    public init(
        packageDirectory: URL,
        cacheDirectory: URL? = nil,
        scratchDirectory: URL? = nil,
        registryConfigurationPath: URL? = nil,
        defaultRegistryURL: String? = nil,
        netrc: SwifterPMNetrcConfiguration = .default,
        disableSandbox: Bool = false,
        forceResolvedVersions: Bool = false,
        skipUpdate: Bool = false,
        writeResolvedFile: Bool = true,
        restorePackage: Bool = true,
        disablePackageInfoCache: Bool = false,
        packageInfoCacheDirectory: URL? = nil,
        scmToRegistryTransformation: SCMToRegistryTransformation = .disabled,
        cachedDirectoryMaterialization: SwifterPMCachedDirectoryMaterialization? = nil,
        manifestEnvironment: [String: String]? = nil,
        resolutionEnvironment: [String: String]? = nil,
        quiet: Bool = false,
        cacheMaxBytes: Int? = nil
    ) {
        self.packageDirectory = packageDirectory
        self.cacheDirectory = cacheDirectory
        self.scratchDirectory = scratchDirectory
        self.registryConfigurationPath = registryConfigurationPath
        self.defaultRegistryURL = defaultRegistryURL
        self.netrc = netrc
        self.disableSandbox = disableSandbox
        self.forceResolvedVersions = forceResolvedVersions
        self.skipUpdate = skipUpdate
        self.writeResolvedFile = writeResolvedFile
        self.restorePackage = restorePackage
        self.disablePackageInfoCache = disablePackageInfoCache
        self.packageInfoCacheDirectory = packageInfoCacheDirectory
        self.scmToRegistryTransformation = scmToRegistryTransformation
        self.cachedDirectoryMaterialization = cachedDirectoryMaterialization
        self.manifestEnvironment = manifestEnvironment
        self.resolutionEnvironment = resolutionEnvironment
        self.quiet = quiet
        self.cacheMaxBytes = cacheMaxBytes
    }
}

public struct SwifterPMRestoreRequest: Sendable {
    public var packageDirectory: URL
    public var cacheDirectory: URL?
    public var scratchDirectory: URL?
    public var registryConfigurationPath: URL?
    public var defaultRegistryURL: String?
    public var netrc: SwifterPMNetrcConfiguration
    public var disableSandbox: Bool
    public var disablePackageInfoCache: Bool
    public var packageInfoCacheDirectory: URL?
    public var cachedDirectoryMaterialization: SwifterPMCachedDirectoryMaterialization?
    public var quiet: Bool
    /// See `SwifterPMResolutionRequest.cacheMaxBytes`.
    public var cacheMaxBytes: Int?

    public init(
        packageDirectory: URL,
        cacheDirectory: URL? = nil,
        scratchDirectory: URL? = nil,
        registryConfigurationPath: URL? = nil,
        defaultRegistryURL: String? = nil,
        netrc: SwifterPMNetrcConfiguration = .default,
        disableSandbox: Bool = false,
        disablePackageInfoCache: Bool = false,
        packageInfoCacheDirectory: URL? = nil,
        cachedDirectoryMaterialization: SwifterPMCachedDirectoryMaterialization? = nil,
        quiet: Bool = false,
        cacheMaxBytes: Int? = nil
    ) {
        self.packageDirectory = packageDirectory
        self.cacheDirectory = cacheDirectory
        self.scratchDirectory = scratchDirectory
        self.registryConfigurationPath = registryConfigurationPath
        self.defaultRegistryURL = defaultRegistryURL
        self.netrc = netrc
        self.disableSandbox = disableSandbox
        self.disablePackageInfoCache = disablePackageInfoCache
        self.packageInfoCacheDirectory = packageInfoCacheDirectory
        self.cachedDirectoryMaterialization = cachedDirectoryMaterialization
        self.quiet = quiet
        self.cacheMaxBytes = cacheMaxBytes
    }
}

public struct SwifterPM: Sendable {
    public init() {}

    public func resolve(_ request: SwifterPMResolutionRequest) async throws
        -> SwifterPMResolutionResult
    {
        try await Environment.withNetrc(try await loadNetrc(request.netrc), quiet: request.quiet) {
            try await Environment.withManifestEnvironment(
                request.manifestEnvironment, resolutionEnvironment: request.resolutionEnvironment
            ) {
                try await Environment.withCachedDirectoryMaterialization(
                    request.cachedDirectoryMaterialization
                ) {
                    try await ManifestCache.withContext(
                        packageDirectory: request.packageDirectory, scratchDirectory: request.scratchDirectory,
                        sharedCacheDirectory: request.cacheDirectory
                    ) {
                        let result = try await CachePruner.retryingWhenOutOfSpace(
                            cacheDirectory: request.cacheDirectory
                        ) {
                            try await RegistryDownloadLayout.withContext(
                                packageDirectory: request.packageDirectory,
                                registryConfigurationPath: request.registryConfigurationPath,
                                defaultRegistryURL: request.defaultRegistryURL
                            ) {
                                try await runResolution(request: request, preferResolvedFile: true)
                            }
                        }
                        try await CachePruner.pruneAfterInstallation(
                            cacheDirectory: request.cacheDirectory, maxBytes: request.cacheMaxBytes
                        )
                        return result
                    }
                }
            }
        }
    }

    public func update(_ request: SwifterPMResolutionRequest) async throws
        -> SwifterPMResolutionResult
    {
        try await Environment.withNetrc(try await loadNetrc(request.netrc), quiet: request.quiet) {
            try await Environment.withManifestEnvironment(
                request.manifestEnvironment, resolutionEnvironment: request.resolutionEnvironment
            ) {
                try await Environment.withCachedDirectoryMaterialization(
                    request.cachedDirectoryMaterialization
                ) {
                    try await ManifestCache.withContext(
                        packageDirectory: request.packageDirectory, scratchDirectory: request.scratchDirectory,
                        sharedCacheDirectory: request.cacheDirectory
                    ) {
                        let result = try await CachePruner.retryingWhenOutOfSpace(
                            cacheDirectory: request.cacheDirectory
                        ) {
                            try await RegistryDownloadLayout.withContext(
                                packageDirectory: request.packageDirectory,
                                registryConfigurationPath: request.registryConfigurationPath,
                                defaultRegistryURL: request.defaultRegistryURL
                            ) {
                                try await runResolution(request: request, preferResolvedFile: false)
                            }
                        }
                        try await CachePruner.pruneAfterInstallation(
                            cacheDirectory: request.cacheDirectory, maxBytes: request.cacheMaxBytes
                        )
                        return result
                    }
                }
            }
        }
    }

    public func restore(_ request: SwifterPMRestoreRequest) async throws {
        try await Environment.withNetrc(try await loadNetrc(request.netrc), quiet: request.quiet) {
            try await Environment.withCachedDirectoryMaterialization(
                request.cachedDirectoryMaterialization
            ) {
                try await ManifestCache.withContext(
                    packageDirectory: request.packageDirectory, scratchDirectory: request.scratchDirectory,
                    sharedCacheDirectory: request.cacheDirectory
                ) {
                    try await CachePruner.retryingWhenOutOfSpace(cacheDirectory: request.cacheDirectory) {
                        try await RegistryDownloadLayout.withContext(
                            packageDirectory: request.packageDirectory,
                            registryConfigurationPath: request.registryConfigurationPath,
                            defaultRegistryURL: request.defaultRegistryURL
                        ) {
                            try await runRestore(request)
                        }
                    }
                    try await CachePruner.pruneAfterInstallation(
                        cacheDirectory: request.cacheDirectory, maxBytes: request.cacheMaxBytes
                    )
                }
            }
        }
    }

    private func loadNetrc(_ configuration: SwifterPMNetrcConfiguration) async throws -> Netrc {
        try await Netrc.resolve(configuration, environment: Environment.current)
    }

    private func runRestore(_ request: SwifterPMRestoreRequest) async throws {
        let package = request.packageDirectory.syntacticallyStandardizedFileURL
        let scratch = request.scratchDirectory ?? package.appendingPathComponent(".build")
        let cache = try await Cache(root: request.cacheDirectory)
        let registryConfig = try await RegistryConfig.load(
            packageDir: package,
            configPath: request.registryConfigurationPath,
            defaultRegistryURL: request.defaultRegistryURL
        )
        let mirrors = try await MirrorConfig.load(
            packageDir: package, configPath: request.registryConfigurationPath
        )
        let resolved = try await ResolvedFile.read(packageDir: package)
        try await WorkspaceRestorer.restorePackage(
            scratchDir: scratch,
            packageDir: package,
            cache: cache,
            registryConfig: registryConfig,
            mirrors: mirrors,
            resolved: resolved,
            progress: request.quiet ? nil : RestoreProgressReporter(),
            disableSandbox: request.disableSandbox
        )
        try await maybeWritePackageInfoCache(
            packageDir: package,
            scratchDir: scratch,
            resolved: resolved,
            mirrors: mirrors,
            cacheDir: request.packageInfoCacheDirectory,
            disablePackageInfoCache: request.disablePackageInfoCache,
            disableSandbox: request.disableSandbox,
            quiet: request.quiet
        )
        try await PhaseTiming.measure("writing workspace state") {
            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package,
                scratchDir: scratch,
                mirrors: mirrors,
                resolved: resolved,
                disableSandbox: request.disableSandbox,
                sourceCacheDirectory: cache.root
            )
        }
    }

    private func runResolution(
        request: SwifterPMResolutionRequest,
        preferResolvedFile: Bool
    ) async throws -> SwifterPMResolutionResult {
        let package = request.packageDirectory.syntacticallyStandardizedFileURL
        let scratch = request.scratchDirectory ?? package.appendingPathComponent(".build")
        try await WorkspaceRestorer.assertNoEditedDependencies(scratchDir: scratch)
        let cacheRoot = try Cache.resolvedRoot(request.cacheDirectory)
        let mirrors = try await MirrorConfig.load(
            packageDir: package, configPath: request.registryConfigurationPath
        )

        // On `resolve`, the seed Package.resolved may still list dependencies
        // that have been removed from the manifest since the last install.
        // Drop orphan pins before either path handles the file, so SwiftPM
        // never chases a location that only the previous manifest reached.
        // `update` and `--force-resolved-versions` bypass this: the former
        // clears the file outright, the latter must not mutate it.
        if preferResolvedFile, request.writeResolvedFile, !request.forceResolvedVersions {
            try await PackageResolver.pruneStalePinsIfNeeded(
                packageDir: package,
                scratchDir: scratch,
                cacheRoot: cacheRoot,
                mirrors: mirrors,
                disableSandbox: request.disableSandbox,
                scmToRegistryTransformation: request.scmToRegistryTransformation
            )
        }

        let registryConfig = try await RegistryConfig.load(
            packageDir: package,
            configPath: request.registryConfigurationPath,
            defaultRegistryURL: request.defaultRegistryURL
        )

        // A cache only helps when it has every pin for this package. Going
        // straight to the native resolver for any missing pin avoids manifest
        // precomputation and restoration work before SwiftPM fetches it.
        // Forced installs must restore the locked versions first, even on a
        // cache miss: native precomputation can reject a valid lockfile when
        // the retained workspace still records another registry version.
        // The restoration path rebuilds that state, then validates with SwiftPM.
        if !(request.forceResolvedVersions && request.restorePackage),
           try await PackageResolver.shouldUseNativeColdPath(
               packageDir: package,
               cacheRoot: cacheRoot,
               registryConfig: registryConfig
           )
        {
            var resolved = try await PackageResolver.resolveWithSwiftPackageManagerProcess(
                packageDir: package,
                scratchDir: scratch,
                cacheDir: cacheRoot,
                registryConfigurationPath: request.registryConfigurationPath,
                defaultRegistryURL: request.defaultRegistryURL,
                disableSandbox: request.disableSandbox,
                scmToRegistryTransformation: request.scmToRegistryTransformation,
                useExistingResolvedFile: preferResolvedFile,
                writeResolvedFile: request.writeResolvedFile,
                forceResolvedVersions: request.forceResolvedVersions,
                forwardOutput: !request.quiet
            )
            if request.writeResolvedFile, !request.forceResolvedVersions {
                // SwiftPM omits originHash below tools version 5.10 and skips the write when the
                // pins are unchanged, so stamp ours as the restoration path does.
                resolved.originHash = try await ResolvedFile.packageOriginHash(packageDir: package)
                try await ResolvedFile.write(packageDir: package, resolved: resolved, mirrors: mirrors)
            }
            let cache = try await Cache(root: cacheRoot)
            try await WorkspaceRestorer.cacheNativeSourceCheckouts(
                scratchDir: scratch,
                cache: cache,
                mirrors: mirrors,
                resolved: resolved
            )
            try await WorkspaceRestorer.cacheNativeRegistryDownloads(
                scratchDir: scratch,
                cache: cache,
                registryConfig: registryConfig,
                resolved: resolved
            )
            if !request.quiet {
                ResolvedFile.print(resolved)
            }
            if request.restorePackage {
                try await maybeWritePackageInfoCache(
                    packageDir: package,
                    scratchDir: scratch,
                    resolved: resolved,
                    mirrors: mirrors,
                    cacheDir: request.packageInfoCacheDirectory,
                    disablePackageInfoCache: request.disablePackageInfoCache,
                    disableSandbox: request.disableSandbox,
                    quiet: request.quiet
                )
            }
            return SwifterPMResolutionResult(resolved)
        }

        let cache = try await Cache(root: cacheRoot)

        let resolved = try await PhaseTiming.measure("loading pins") {
            try await PackageResolver.resolveOrLoad(
                packageDir: package,
                scratchDir: scratch,
                cache: cache,
                registryConfig: registryConfig,
                mirrors: mirrors,
                registryConfigurationPath: request.registryConfigurationPath,
                defaultRegistryURL: request.defaultRegistryURL,
                disableSandbox: request.disableSandbox,
                scmToRegistryTransformation: request.scmToRegistryTransformation,
                preferResolvedFile: preferResolvedFile,
                readOnly: request.forceResolvedVersions,
                skipUpdate: request.skipUpdate,
                writeResolvedFile: request.writeResolvedFile,
                progress: request.quiet ? nil : ResolutionProgressReporter()
            )
        }

        if !request.quiet {
            ResolvedFile.print(resolved)
        }
        if request.restorePackage {
            try await WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                packageDir: package,
                cache: cache,
                registryConfig: registryConfig,
                mirrors: mirrors,
                resolved: resolved,
                progress: request.quiet ? nil : RestoreProgressReporter(),
                disableSandbox: request.disableSandbox
            )
            try await maybeWritePackageInfoCache(
                packageDir: package,
                scratchDir: scratch,
                resolved: resolved,
                mirrors: mirrors,
                cacheDir: request.packageInfoCacheDirectory,
                disablePackageInfoCache: request.disablePackageInfoCache,
                disableSandbox: request.disableSandbox,
                quiet: request.quiet
            )
            try await PhaseTiming.measure("writing workspace state") {
                try await WorkspaceRestorer.writeWorkspaceState(
                    packageDir: package,
                    scratchDir: scratch,
                    mirrors: mirrors,
                    resolved: resolved,
                    disableSandbox: request.disableSandbox,
                    sourceCacheDirectory: cache.root
                )
            }
        }

        // With the pins restored, confirm they still satisfy the manifest the
        // same way SwiftPM would. We only do this once the checkouts exist so
        // SwiftPM reuses the restored workspace state and the check stays a fast
        // precomputation rather than a fresh resolve.
        if request.forceResolvedVersions, request.restorePackage {
            try await PackageResolver.assertResolvedFileUpToDate(
                packageDir: package,
                scratchDir: scratch,
                cacheDir: cache.root,
                registryConfigurationPath: request.registryConfigurationPath,
                defaultRegistryURL: request.defaultRegistryURL,
                disableSandbox: request.disableSandbox,
                scmToRegistryTransformation: request.scmToRegistryTransformation
            )
        } else if request.restorePackage, request.writeResolvedFile {
            try await PackageResolver.recordMissingPrebuilts(
                resolved: resolved,
                packageDir: package,
                scratchDir: scratch,
                cacheDir: cache.root,
                registryConfigurationPath: request.registryConfigurationPath,
                defaultRegistryURL: request.defaultRegistryURL,
                disableSandbox: request.disableSandbox,
                scmToRegistryTransformation: request.scmToRegistryTransformation
            )
        }
        return SwifterPMResolutionResult(resolved)
    }

    private func maybeWritePackageInfoCache(
        packageDir: URL,
        scratchDir: URL,
        resolved: ResolvedPins,
        mirrors: MirrorConfig,
        cacheDir: URL?,
        disablePackageInfoCache: Bool,
        disableSandbox: Bool,
        quiet: Bool
    ) async throws {
        guard !disablePackageInfoCache else { return }
        try await PhaseTiming.measure("writing the package info cache") {
            try await PackageInfoCacheWriter.write(
                packageDir: packageDir,
                scratchDir: scratchDir,
                resolved: resolved,
                mirrors: mirrors,
                cacheDir: cacheDir,
                disableSandbox: disableSandbox,
                quiet: quiet
            )
        }
    }
}

extension SwifterPMResolutionResult {
    init(_ resolved: ResolvedPins) {
        originHash = resolved.originHash
        pins = resolved.pins.map(SwifterPMResolvedPin.init)
    }
}

extension SwifterPMResolvedPin {
    init(_ pin: ResolvedPin) {
        identity = pin.identity
        kind = pin.kind
        location = pin.location
        branch = pin.state.branch
        revision = pin.state.revision
        version = pin.state.version
        originalLocation = pin.originalLocation
    }
}
