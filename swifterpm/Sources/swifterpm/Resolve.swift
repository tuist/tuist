import Foundation

enum PackageResolver {
    static func resolve(
        packageDir: URL,
        scratchDir: URL? = nil,
        cache: Cache,
        registryConfig _: RegistryConfig,
        mirrors: MirrorConfig,
        registryConfigurationPath: URL? = nil,
        defaultRegistryURL: String? = nil,
        disableSandbox: Bool,
        scmToRegistryTransformation: SCMToRegistryTransformation = .disabled,
        useExistingResolvedFile: Bool = true,
        writeResolvedFile: Bool = true,
        progress: ResolutionProgressReporter? = nil
    ) async throws -> ResolvedPins {
        let manifest = try await ManifestLoader.dumpPackage(
            packageDir: packageDir, disableSandbox: disableSandbox
        )
        var manifestDependencies = try ManifestParser.dependencies(manifest)
        let localPackages = try await ManifestFileSystemDependencyGraph.collect(
            rootPackageDir: packageDir,
            rootManifest: manifest,
            disableSandbox: disableSandbox
        )
        for localPackage in localPackages {
            manifestDependencies.append(contentsOf: try ManifestParser.dependencies(localPackage.manifest))
        }
        let dependencies = manifestDependencies
        let originHash = try await originHash(packageDir: packageDir)
        guard !dependencies.isEmpty else {
            // Match SwiftPM's `saveResolvedFile` schema selection: V3 (with
            // originHash) for tools > 5.9, V2 for >= 5.6, V1 otherwise.
            // `ResolvedFile.write` removes the file when pins is empty, so this
            // version is only observed by in-memory consumers — but we still
            // match SwiftPM's choice rather than hardcoding one.
            let toolsVersion = try await packageToolsVersion(packageDir: packageDir)
            let resolved = ResolvedPins(
                originHash: originHash,
                pins: [],
                version: resolvedFileSchemaVersion(toolsVersion: toolsVersion)
            )
            if writeResolvedFile {
                try await ResolvedFile.write(packageDir: packageDir, resolved: resolved, mirrors: mirrors)
            }
            return resolved
        }

        progress?.started(
            rootVersionedDependencies: dependencies.filter {
                ManifestParser.versionRange(for: $0.requirement) != nil
            }.count,
            fixedDependencies: dependencies.filter {
                ManifestParser.versionRange(for: $0.requirement) == nil
            }.count
        )

        var resolved = try await resolveWithSwiftPackageManagerProcess(
            packageDir: packageDir,
            scratchDir: scratchDir,
            cacheDir: cache.root,
            registryConfigurationPath: registryConfigurationPath,
            defaultRegistryURL: defaultRegistryURL,
            disableSandbox: disableSandbox,
            scmToRegistryTransformation: scmToRegistryTransformation,
            useExistingResolvedFile: useExistingResolvedFile,
            writeResolvedFile: writeResolvedFile,
            forwardOutput: progress != nil
        )
        resolved.originHash = originHash
        resolved.pins = dedupePinsByIdentity(resolved.pins)
        resolved = resolved.normalizedForResolvedFile(mirrors: mirrors)
        if writeResolvedFile {
            // SwiftPM writes Package.resolved with its own originHash; rewrite
            // with ours so consumers can detect manifest changes.
            try await ResolvedFile.write(packageDir: packageDir, resolved: resolved, mirrors: mirrors)
        }
        progress?.finished(pinCount: resolved.pins.count)
        return resolved
    }

    private struct ResolvedFileSnapshot {
        let data: Data?
    }

    static func resolveWithSwiftPackageManagerProcess(
        packageDir: URL,
        scratchDir: URL?,
        cacheDir: URL,
        registryConfigurationPath: URL?,
        defaultRegistryURL: String?,
        disableSandbox: Bool,
        scmToRegistryTransformation: SCMToRegistryTransformation,
        useExistingResolvedFile: Bool,
        writeResolvedFile: Bool,
        forceResolvedVersions: Bool = false,
        forwardOutput: Bool
    ) async throws -> ResolvedPins {
        let authentication = try await NativeRegistryAuthentication.prepare(
            packageDir: packageDir,
            registryConfigurationPath: registryConfigurationPath,
            defaultRegistryURL: defaultRegistryURL,
            disableSandbox: disableSandbox,
            scmToRegistryTransformation: scmToRegistryTransformation
        )
        let resolvedPath = packageDir.appendingPathComponent("Package.resolved")
        let effectiveScratchDir = scratchDir ?? packageDir.appendingPathComponent(".build")
        // `swift package resolve` also reads pins from
        // `<scratch>/workspace-state.json` when Package.resolved is missing,
        // so a stale workspace state silently pins the resolve at whatever
        // the previous install had checked out — the exact scenario `update`
        // exists to escape. Clear both together and let SwiftPM rewrite each
        // from the fresh solver output.
        let workspaceStatePath = effectiveScratchDir.appendingPathComponent("workspace-state.json")
        let scratchLock = try await PathLock.acquire(
            at: effectiveScratchDir.appendingPathComponent(".swifterpm.lock")
        )
        defer { withExtendedLifetime(scratchLock) {} }
        let existingCheckouts = effectiveScratchDir.appendingPathComponent("checkouts")
        let preexisting = try await fileSystem.exists(existingCheckouts.absolutePath)
            ? Set(try await fileSystem.contentsOfDirectory(at: existingCheckouts).map(\.lastPathComponent)) : []
        try await WorkspaceRestorer.assertNoEditedDependencies(scratchDir: effectiveScratchDir)
        let prepared = try await NativeWorkspace.prepare(scratchDir: effectiveScratchDir)
        let resolvedSnapshot =
            (!writeResolvedFile || !useExistingResolvedFile)
                ? try await snapshotResolvedFile(at: resolvedPath) : nil
        let workspaceStateSnapshot =
            !useExistingResolvedFile
                ? try await snapshotResolvedFile(at: workspaceStatePath) : nil
        if !useExistingResolvedFile {
            try? await fileSystem.removePath(resolvedPath)
            try? await fileSystem.removePath(workspaceStatePath)
        }

        do {
            try await runNativeResolution(
                packageDir: packageDir,
                scratchDir: scratchDir,
                cacheDir: cacheDir,
                registryConfigurationPath: registryConfigurationPath,
                defaultRegistryURL: defaultRegistryURL,
                disableSandbox: disableSandbox,
                scmToRegistryTransformation: scmToRegistryTransformation,
                authentication: authentication,
                environment: Environment.resolution,
                forceResolvedVersions: forceResolvedVersions,
                forwardOutput: forwardOutput
            )
            let resolvedPathExists = try await fileSystem.exists(resolvedPath.absolutePath)
            var resolved = resolvedPathExists
                ? try await ResolvedFile.read(packageDir: packageDir)
                : ResolvedPins(originHash: nil, pins: [], version: 3)
            let currentCheckouts = try await fileSystem.exists(existingCheckouts.absolutePath)
                ? Set(try await fileSystem.contentsOfDirectory(at: existingCheckouts).map(\.lastPathComponent)) : []
            resolved.nativeOwnedCheckouts = prepared.union(currentCheckouts.subtracting(preexisting))
            if !writeResolvedFile, let resolvedSnapshot {
                try await restoreResolvedFile(resolvedSnapshot, at: resolvedPath)
                if let workspaceStateSnapshot {
                    try await restoreResolvedFile(workspaceStateSnapshot, at: workspaceStatePath)
                }
            }
            return resolved
        } catch {
            if let resolvedSnapshot {
                try? await restoreResolvedFile(resolvedSnapshot, at: resolvedPath)
            }
            if let workspaceStateSnapshot {
                try? await restoreResolvedFile(workspaceStateSnapshot, at: workspaceStatePath)
            }
            throw error
        }
    }

    private static func runNativeResolution(
        packageDir: URL,
        scratchDir: URL?,
        cacheDir: URL,
        registryConfigurationPath: URL?,
        defaultRegistryURL: String?,
        disableSandbox: Bool,
        scmToRegistryTransformation: SCMToRegistryTransformation,
        authentication: NativeRegistryAuthentication.Plan,
        environment: [String: String]?,
        forceResolvedVersions: Bool,
        forwardOutput: Bool
    ) async throws {
        // SwiftPM runs every manifest with this environment, so credentials reach it only through a private netrc file.
        let base = environment.map(Environment.normalized) ?? Environment.current
        let hasCredential = ["SWIFTPM_SOURCE_CONTROL_TOKEN", "SWIFTPM_NETRC_DATA"].contains { !(base[$0] ?? "").isEmpty }
        // Without credentials, keep the caller's environment, including inheriting the process's when it is nil.
        var environment = hasCredential ? base : environment
        let netrcContents: String?
        let netrcArguments: [String]?
        switch authentication {
        case let .inlineNetrc(contents):
            // Only when no source-control token is set; the bridge already carries the inline entries.
            environment?["SWIFTPM_NETRC_DATA"] = nil
            environment?["SWIFTPM_SOURCE_CONTROL_TOKEN"] = nil
            netrcContents = contents
            netrcArguments = ["--netrc"] + (Environment.netrc.keychainDisabled ? ["--disable-keychain"] : [])
        case .native:
            var supportsEnvironmentCredentials = false
            if hasCredential {
                let version = try await SystemProcess.run("swift", ["--version"], customEnvironment: base).stdoutString
                supportsEnvironmentCredentials = NativeRegistryAuthentication.supportsEnvironmentCredentials(version)
            }
            // Older toolchains only lose the variables, so they need no registry settings. Settings native SwiftPM
            // cannot read the same way, such as a `--config-path` naming a file, are unknown: credentials are withheld.
            var registryHosts: [String]? = []
            if supportsEnvironmentCredentials {
                do {
                    registryHosts = try await RegistryConfig.loadForNativeResolution(
                        packageDir: packageDir, configPath: registryConfigurationPath, defaultRegistryURL: defaultRegistryURL
                    ).registryURLs.compactMap(\.host)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    registryHosts = nil
                }
            }
            let credentials = HTTPAuthorization.nativeCredentials(
                environment: base,
                netrc: Environment.netrc,
                registryHosts: registryHosts,
                supportsEnvironmentCredentials: supportsEnvironmentCredentials
            )
            if hasCredential {
                environment = credentials.environment
            }
            netrcContents = credentials.netrcFile
            netrcArguments = credentials.netrcArguments
        }
        let arguments = swiftPackageResolveArguments(
            packageDir: packageDir,
            scratchDir: scratchDir,
            cacheDir: cacheDir,
            registryConfigurationPath: registryConfigurationPath,
            defaultRegistryURL: defaultRegistryURL,
            disableSandbox: disableSandbox,
            scmToRegistryTransformation: scmToRegistryTransformation,
            forceResolvedVersions: forceResolvedVersions,
            netrcArguments: netrcArguments
        )
        try await SystemProcess.run(
            netrcContents != nil ? "/bin/sh" : "swift",
            netrcContents != nil
                ? ["-c", NativeRegistryAuthentication.credentialOwnerScript, "swifterpm-netrc", "swift"] + arguments
                : arguments,
            workingDirectory: packageDir,
            customEnvironment: environment,
            input: netrcContents ?? "",
            gracefulShutdown: netrcContents != nil,
            forwardOutput: forwardOutput
        )
    }

    /// Returns true when SwifterPM cannot restore every pinned dependency from
    /// its own source cache. In that case native SwiftPM is the shortest
    /// correct path: it is already responsible for fetching each missing pin.
    ///
    /// Registry pins are probed the same way, against the checksum marker the cache keeps
    /// inside each registry release. Keying the cache path on identity, version and registry
    /// URL alone is what makes that probe possible without asking the registry anything.
    static func shouldUseNativeColdPath(
        packageDir: URL,
        cacheRoot: URL,
        registryConfig: RegistryConfig
    ) async throws -> Bool {
        let resolvedPath = packageDir.appendingPathComponent("Package.resolved")
        guard try await fileSystem.exists(resolvedPath.absolutePath) else {
            return true
        }

        let pins = try await ResolvedFile.read(packageDir: packageDir).pins
        guard pins.allSatisfy({
            PinKind.isSourceControl($0.kind)
                || PinKind.isRegistry($0.kind)
                || $0.kind == "fileSystem"
        })
        else {
            return false
        }

        for pin in pins {
            guard PinKind.isSourceControl(pin.kind) else {
                guard PinKind.isRegistry(pin.kind) else {
                    return true
                }
                guard try await WorkspaceRestorer.cachedRegistrySourceExists(
                    cacheRoot: cacheRoot,
                    registryConfig: registryConfig,
                    pin: pin
                ) else {
                    return true
                }
                continue
            }
            let source = try Cache.sourcePath(root: cacheRoot, pin: pin)
            guard try await fileSystem.exists(source.appendingPathComponent("Package.swift").absolutePath) else {
                return true
            }
        }
        return false
    }

    private static func swiftPackageResolveArguments(
        packageDir: URL,
        scratchDir: URL?,
        cacheDir: URL,
        registryConfigurationPath: URL?,
        defaultRegistryURL: String?,
        disableSandbox: Bool,
        scmToRegistryTransformation: SCMToRegistryTransformation,
        forceResolvedVersions: Bool = false,
        netrcArguments: [String]? = nil
    ) -> [String] {
        var arguments = [
            "package",
            "--package-path",
            packageDir.path,
            "--cache-path",
            cacheDir.path,
        ]
        if let scratchDir {
            arguments.append(contentsOf: ["--scratch-path", scratchDir.path])
        }
        if let registryConfigurationPath {
            arguments.append(contentsOf: ["--config-path", registryConfigurationPath.path])
        }
        if let defaultRegistryURL {
            arguments.append(contentsOf: ["--default-registry-url", defaultRegistryURL])
        }
        if disableSandbox {
            arguments.append("--disable-sandbox")
        }
        // The compatibility owner supplies its own netrc flags; normal invocations
        // preserve the configured provider selection and any filtered environment.
        arguments.append(contentsOf: netrcArguments ?? Environment.netrc.swiftPackageArguments)
        switch scmToRegistryTransformation {
        case .disabled:
            arguments.append("--disable-scm-to-registry-transformation")
        case .useRegistryIdentityForSCM:
            arguments.append("--use-registry-identity-for-scm")
        case .replaceSCMWithRegistry:
            arguments.append("--replace-scm-with-registry")
        }
        if forceResolvedVersions {
            arguments.append("--force-resolved-versions")
        }
        arguments.append("resolve")
        return arguments
    }

    private static func snapshotResolvedFile(at path: URL) async throws -> ResolvedFileSnapshot {
        guard try await fileSystem.exists(path.absolutePath) else {
            return ResolvedFileSnapshot(data: nil)
        }
        return ResolvedFileSnapshot(data: try await fileSystem.readFile(at: path.absolutePath))
    }

    private static func restoreResolvedFile(_ snapshot: ResolvedFileSnapshot, at path: URL) async throws {
        if let data = snapshot.data {
            try await fileSystem.atomicWrite(data, to: path)
        } else {
            try await fileSystem.removePath(path)
        }
    }

    /// Drop pins whose declaring dependency has been removed from the
    /// manifest since the seed `Package.resolved` was written. Native
    /// SwiftPM's `swift package resolve` tries to fetch every pin it sees,
    /// so an orphan whose location no longer resolves (a private mirror
    /// gone, a revoked network, a moved repo) aborts the whole resolve
    /// instead of being dropped as unused.
    ///
    /// Only prunes when the manifest actually diverged from the seed
    /// (originHash mismatch) and only pins whose identity is definitely no
    /// longer declared by the root manifest or any local package under it.
    /// Direct-dep pins keep their exact recorded versions; transitives of
    /// pruned direct deps are dropped along with them and re-resolved from
    /// the remaining manifest, matching the behavior of a `resolve` that
    /// never saw the removed dependency in the first place.
    ///
    /// Package.resolved is rewritten in place so both the warm and cold
    /// paths see the pruned seed. Reachable package manifests are inspected
    /// from version-specific cached sources or registry downloads before a
    /// pin is considered orphaned. Unversioned scratch checkouts and local
    /// repositories may describe another revision and cannot establish reachability.
    /// If a reachable manifest is unavailable or cannot be evaluated, pruning
    /// is skipped and normal resolution handles the current requirements.
    ///
    /// `workspace-state.json` is cleared when pruning happens, because SwiftPM
    /// otherwise re-associates the seed with the stale checkout state and still
    /// reaches for the orphan.
    static func pruneStalePinsIfNeeded(
        packageDir: URL,
        scratchDir: URL,
        cacheRoot: URL,
        mirrors: MirrorConfig,
        disableSandbox: Bool,
        scmToRegistryTransformation: SCMToRegistryTransformation = .disabled
    ) async throws {
        let resolvedPath = packageDir.appendingPathComponent("Package.resolved")
        guard try await fileSystem.exists(resolvedPath.absolutePath) else { return }

        let resolved = try await ResolvedFile.read(packageDir: packageDir)
        guard !resolved.pins.isEmpty else { return }

        let currentOriginHash = try await originHash(packageDir: packageDir)
        guard resolved.originHash != currentOriginHash else { return }

        let manifest = try await ManifestLoader.dumpPackage(
            packageDir: packageDir, disableSandbox: disableSandbox
        )
        var dependencies = try ManifestParser.dependencies(manifest)
        let localPackages = try await ManifestFileSystemDependencyGraph.collect(
            rootPackageDir: packageDir,
            rootManifest: manifest,
            disableSandbox: disableSandbox
        )
        for localPackage in localPackages {
            dependencies.append(contentsOf: try ManifestParser.dependencies(localPackage.manifest))
        }
        var expectedIdentities = Set(dependencies.map { mirrors.identity(of: $0) })
        let transformedIdentities = Set(resolved.pins.filter { pin in
            switch scmToRegistryTransformation {
            case .disabled:
                false
            case .replaceSCMWithRegistry:
                PinKind.isRegistry(pin.kind)
            case .useRegistryIdentityForSCM:
                PinKind.isSourceControl(pin.kind) && MirrorConfig.isRegistryIdentity(pin.identity)
            }
        }.map { $0.identity.lowercased() })
        // The registry can map a source-control URL to an unrelated identity,
        // and the pin may omit the original URL. Preserve transformed pins only
        // while a reachable manifest still declares a source-control dependency.
        if dependencies.contains(where: { $0.kind == .sourceControl }) {
            expectedIdentities.formUnion(transformedIdentities)
        }
        guard let registryPaths = try? await RegistryDownloadPaths(pins: resolved.pins, scratchDir: scratchDir) else {
            return
        }
        var identitiesToInspect = Array(expectedIdentities)
        var inspectedIdentities = Set<String>()
        while let identity = identitiesToInspect.popLast() {
            guard inspectedIdentities.insert(identity).inserted,
                  let pin = resolved.pins.first(where: {
                      $0.identity.lowercased() == identity
                  })
            else {
                continue
            }

            // A pin that is not directly declared can still be a valid
            // transitive dependency. Only prune once every reachable package
            // has a materialized manifest that we can inspect. If a direct
            // package is unavailable, retaining the unknown pins is safer than
            // deleting a valid transitive lock entry.
            guard let manifest = try? await manifestForPin(
                pin,
                scratchDir: scratchDir,
                cacheRoot: cacheRoot,
                registryPaths: registryPaths,
                disableSandbox: disableSandbox
            ), let dependencies = try? ManifestParser.dependencies(manifest) else {
                return
            }
            for dependency in dependencies {
                if dependency.kind == .sourceControl {
                    for transformedIdentity in transformedIdentities
                        where expectedIdentities.insert(transformedIdentity).inserted
                    {
                        identitiesToInspect.append(transformedIdentity)
                    }
                }
                let dependencyIdentity = mirrors.identity(of: dependency)
                if expectedIdentities.insert(dependencyIdentity).inserted {
                    identitiesToInspect.append(dependencyIdentity)
                }
            }
        }

        let survivors = resolved.pins.filter {
            expectedIdentities.contains($0.identity.lowercased())
        }
        guard survivors.count != resolved.pins.count else { return }

        var pruned = resolved
        pruned.pins = survivors
        try await ResolvedFile.write(packageDir: packageDir, resolved: pruned, mirrors: mirrors)

        let workspaceStatePath = scratchDir.appendingPathComponent("workspace-state.json")
        if try await fileSystem.exists(workspaceStatePath.absolutePath) {
            try? await fileSystem.removePath(workspaceStatePath)
        }
    }

    private static func manifestForPin(
        _ pin: ResolvedPin,
        scratchDir: URL,
        cacheRoot: URL,
        registryPaths: RegistryDownloadPaths,
        disableSandbox: Bool
    ) async throws -> Any? {
        var candidates: [URL] = []
        if PinKind.isRegistry(pin.kind),
           let subpath = try? registryPaths.subpath(for: pin)
        {
            candidates.append(
                scratchDir
                    .appendingPathComponent("registry/downloads")
                    .appendingPathComponent(subpath)
            )
        }
        if let cached = try? Cache.sourcePath(root: cacheRoot, pin: pin) {
            candidates.append(cached)
        }
        for candidate in candidates {
            guard try await fileSystem.exists(
                candidate.appendingPathComponent("Package.swift").absolutePath
            ) else {
                continue
            }
            return try await ManifestLoader.dumpPackage(
                packageDir: candidate,
                disableSandbox: disableSandbox
            )
        }
        return nil
    }

    /// Load the resolved pins for `packageDir`, resolving fresh only when
    /// needed. Centralizes the read-only / current-file / seed-and-resolve
    /// decision so every entry point (and any `SwifterPMCore` embedder) seeds
    /// the solver identically instead of re-resolving from scratch.
    static func resolveOrLoad(
        packageDir: URL,
        scratchDir: URL? = nil,
        cache: Cache,
        registryConfig: RegistryConfig,
        mirrors: MirrorConfig,
        registryConfigurationPath: URL? = nil,
        defaultRegistryURL: String? = nil,
        disableSandbox: Bool,
        scmToRegistryTransformation: SCMToRegistryTransformation,
        preferResolvedFile: Bool,
        readOnly: Bool,
        skipUpdate: Bool,
        writeResolvedFile: Bool,
        progress: ResolutionProgressReporter?
    ) async throws -> ResolvedPins {
        let resolvedFileURL = packageDir.appendingPathComponent("Package.resolved")
        let resolvedFileExists = try await fileSystem.exists(resolvedFileURL.absolutePath)
        if readOnly {
            guard resolvedFileExists else {
                // A missing Package.resolved under `--force-resolved-versions`
                // is the normal shape of an all-local package graph: there are
                // no versioned pins to force, and SwiftPM's own
                // `swift package resolve --force-resolved-versions` succeeds as a
                // no-op there and writes no lockfile. Match that with an empty pin
                // set instead of erroring. A graph that genuinely needs a lockfile
                // (unpinned remote dependencies) still fails, because
                // `assertResolvedFileUpToDate` delegates the check back to SwiftPM
                // once the checkouts are materialized. The version is unobserved
                // here since empty pins are never serialized on this path.
                return ResolvedPins(originHash: nil, pins: [], version: 3)
            }
            // The pins are trusted as-is here; whether they're still in sync with
            // the manifest is verified by `assertResolvedFileUpToDate`, which the
            // resolution flow runs once the checkouts are materialized.
            return try await ResolvedFile.read(packageDir: packageDir)
        }
        // `--skip-update` is an explicit "trust the on-disk pins" signal:
        // read the file as-is even when it predates the `originHash` field
        // (SwiftPM Package.resolved v2). Tightening this to `readIfCurrent`
        // would silently fall through to a full resolve for every v2 file.
        // SwiftPM still resolves again, even with `--skip-update`, when a mirror now maps a pin
        // to a package with another identity.
        if skipUpdate, resolvedFileExists {
            let existing = try await ResolvedFile.read(packageDir: packageDir)
            if existing.pins.allSatisfy(mirrors.isConsistent(with:)),
               try await mirroredRegistryDependenciesArePinned(
                   by: existing, mirrors: mirrors, packageDir: packageDir, disableSandbox: disableSandbox
               )
            {
                return existing
            }
        }
        if preferResolvedFile,
           let existing = try await ResolvedFile.readIfCurrent(packageDir: packageDir),
           existing.pins.allSatisfy(mirrors.isConsistent(with:)),
           try await mirroredRegistryDependenciesArePinned(
               by: existing, mirrors: mirrors, packageDir: packageDir, disableSandbox: disableSandbox
           ),
           try await localPackageDependenciesArePinned(
               by: existing, mirrors: mirrors, packageDir: packageDir, disableSandbox: disableSandbox
           )
        {
            return try await normalizeLoadedResolvedFile(
                existing, packageDir: packageDir, mirrors: mirrors, writeResolvedFile: writeResolvedFile
            )
        }
        // Mirror SwiftPM: `resolve` seeds the solver with the existing
        // Package.resolved (even a stale one) so only pins that no longer
        // satisfy the manifest change; `update` resolves from scratch. The
        // file is missing or stale here; if it exists, parse it strictly so a
        // corrupted Package.resolved surfaces instead of silently degrading
        // to an empty seed.
        let useExistingResolvedFile: Bool
        if preferResolvedFile, resolvedFileExists {
            _ = try await ResolvedFile.read(packageDir: packageDir)
            useExistingResolvedFile = true
        } else {
            useExistingResolvedFile = false
        }
        return try await resolve(
            packageDir: packageDir,
            scratchDir: scratchDir,
            cache: cache,
            registryConfig: registryConfig,
            mirrors: mirrors,
            registryConfigurationPath: registryConfigurationPath,
            defaultRegistryURL: defaultRegistryURL,
            disableSandbox: disableSandbox,
            scmToRegistryTransformation: scmToRegistryTransformation,
            useExistingResolvedFile: useExistingResolvedFile,
            writeResolvedFile: writeResolvedFile,
            progress: progress
        )
    }

    /// The `originHash` does not cover the mirrors, and a registry pin only records the identity
    /// a mirror resolved to, so a changed registry mirror shows up as a dependency of the root or
    /// of a local package whose mirrored identity has no pin.
    private static func mirroredRegistryDependenciesArePinned(
        by resolved: ResolvedPins,
        mirrors: MirrorConfig,
        packageDir: URL,
        disableSandbox: Bool
    ) async throws -> Bool {
        guard !mirrors.isEmpty else { return true }
        let manifest = try await ManifestLoader.dumpPackage(
            packageDir: packageDir, disableSandbox: disableSandbox
        )
        var dependencies = try ManifestParser.dependencies(manifest)
        for localPackage in try await ManifestFileSystemDependencyGraph.collect(
            rootPackageDir: packageDir,
            rootManifest: manifest,
            disableSandbox: disableSandbox
        ) {
            dependencies.append(contentsOf: try ManifestParser.requiredDependencies(localPackage.manifest))
        }
        return mirrors.registryDependenciesArePinned(dependencies, by: resolved.pins)
    }

    /// The `originHash` only covers the root `Package.swift`, so it stays the same
    /// when a local package declares different dependencies, whether its manifest
    /// was edited or branches on `Context.environment`. Every remote dependency a
    /// local package's products require must have a pin that satisfies its
    /// requirement for the resolved file to be current. SwiftPM does not pin a local
    /// package's test-only or unused dependencies.
    private static func localPackageDependenciesArePinned(
        by resolved: ResolvedPins,
        mirrors: MirrorConfig,
        packageDir: URL,
        disableSandbox: Bool
    ) async throws -> Bool {
        let manifest = try await ManifestLoader.dumpPackage(
            packageDir: packageDir, disableSandbox: disableSandbox
        )
        let localPackages = try await ManifestFileSystemDependencyGraph.collect(
            rootPackageDir: packageDir,
            rootManifest: manifest,
            disableSandbox: disableSandbox
        )
        for localPackage in localPackages {
            for dependency in try ManifestParser.requiredDependencies(localPackage.manifest) {
                guard resolved.pins.contains(where: { pin($0, satisfies: dependency, mirrors: mirrors) }) else {
                    return false
                }
            }
        }
        return true
    }

    private static func pin(
        _ pin: ResolvedPin,
        satisfies dependency: ManifestDependency,
        mirrors: MirrorConfig
    ) -> Bool {
        let identity = mirrors.identity(of: dependency)
        var pinIdentities: Set<String> = [pin.identity.lowercased()]
        if let originalLocation = pin.originalLocation {
            pinIdentities.insert(ResolvedPin.identity(package: nil, location: originalLocation))
        }
        // A registry pin that replaced a source-control dependency is identified as
        // `scope.name`, and SwiftPM does not always record its `originalLocation`.
        if PinKind.isRegistry(pin.kind),
           let name = pin.identity.split(separator: ".", maxSplits: 1).last
        {
            pinIdentities.insert(name.lowercased())
        }
        guard pinIdentities.contains(identity) else {
            return false
        }
        switch dependency.requirement {
        case let .branch(branch):
            return pin.state.branch == branch
        case let .revision(revision):
            return pin.state.revision == revision
        case .exact, .range:
            guard let range = ManifestParser.versionRange(for: dependency.requirement),
                  let version = pin.state.version.flatMap({ try? SemVer($0) })
            else { return false }
            return range.contains(version)
        }
    }

    /// Reject an out-of-date `Package.resolved` under `--force-resolved-versions`
    /// the same way SwiftPM does, by delegating to SwiftPM itself rather than
    /// reimplementing its resolver precomputation.
    ///
    /// The `readOnly` path restores the pins verbatim, so a manifest that has
    /// drifted from its lockfile (an `exact:` bumped without re-resolving, a new
    /// dependency added, a version requirement changed to a branch, …) would
    /// otherwise be built against the stale pins and exit successfully — whereas
    /// `swift package resolve --force-resolved-versions` fails closed with an
    /// "out-of-date resolved file" error. We run exactly that command once the
    /// checkouts are materialized: SwiftPM reuses the restored workspace state,
    /// so the check is a fast precomputation (no fetch) and inherits SwiftPM's
    /// full out-of-date semantics — direct, transitive, added/removed packages,
    /// and version/branch/revision requirement changes alike. The command's
    /// output is captured (not forwarded) so that, on the non-zero exit, the
    /// SwiftPM out-of-date diagnostic on stderr becomes the `ToolError` message
    /// instead of a bare exit code.
    /// A pass is recorded under its inputs (`ResolvedFileValidation`) and reused for the same
    /// inputs, in this or another scratch directory.
    static func assertResolvedFileUpToDate(
        packageDir: URL,
        scratchDir: URL?,
        cacheDir: URL,
        registryConfigurationPath: URL?,
        defaultRegistryURL: String?,
        disableSandbox: Bool,
        scmToRegistryTransformation: SCMToRegistryTransformation
    ) async throws {
        let scratch = scratchDir ?? packageDir.appendingPathComponent(".build")
        let scratchLock = try await PathLock.acquire(at: scratch.appendingPathComponent(".swifterpm.lock"))
        defer { withExtendedLifetime(scratchLock) {} }
        let validationKey = await ResolvedFileValidation.key(
            packageDir: packageDir,
            scratchDir: scratch,
            registryConfigurationPath: registryConfigurationPath,
            defaultRegistryURL: defaultRegistryURL,
            disableSandbox: disableSandbox,
            scmToRegistryTransformation: scmToRegistryTransformation
        )
        if let validationKey, await ResolvedFileValidation.isRecorded(key: validationKey, cacheDir: cacheDir) {
            Environment.debugHandler?("Package.resolved passed SwiftPM's validation with the same inputs before; skipping it")
            return
        }
        try await PhaseTiming.measure("validating Package.resolved with SwiftPM") {
            _ = try await NativeWorkspace.prepare(scratchDir: scratch)
            // The restored workspace makes this a no-fetch validation. Legacy environment
            // providers are irrelevant here, and refusing them would break warm installs.
            // Use the manifest environment so rotating fetch credentials cannot invalidate
            // SwiftPM's native manifest cache or change the graph being validated.
            try await runNativeResolution(
                packageDir: packageDir,
                scratchDir: scratchDir,
                cacheDir: cacheDir,
                registryConfigurationPath: registryConfigurationPath,
                defaultRegistryURL: defaultRegistryURL,
                disableSandbox: disableSandbox,
                scmToRegistryTransformation: scmToRegistryTransformation,
                authentication: .native,
                environment: Environment.manifestValues,
                forceResolvedVersions: true,
                forwardOutput: false
            )
        }
        // Inputs that changed while SwiftPM ran, including prebuilts it recorded, were not the
        // ones validated under this key.
        if let validationKey,
           await ResolvedFileValidation.key(
               packageDir: packageDir,
               scratchDir: scratch,
               registryConfigurationPath: registryConfigurationPath,
               defaultRegistryURL: defaultRegistryURL,
               disableSandbox: disableSandbox,
               scmToRegistryTransformation: scmToRegistryTransformation
           ) == validationKey
        {
            await ResolvedFileValidation.record(key: validationKey, cacheDir: cacheDir)
        }
    }

    /// The restoration path cannot fetch prebuilts (`WorkspacePrebuilts`), so without this a warm install into a scratch
    /// directory that has none recorded, such as a fresh checkout, builds swift-syntax from source although SwiftPM would
    /// have downloaded its prebuilt `MacroSupport`. SwiftPM records prebuilts whenever it resolves, and the forced-lockfile
    /// validation resolves against the restored workspace without fetching sources, so run it when a source-control
    /// swift-syntax pin has no recorded prebuilt. It only runs again for the same inputs when it recorded some, since a
    /// validation that left the prebuilts unchanged is reused. Prebuilts are an optimization, so failures only warn, and only
    /// when SwiftPM recorded none. Preparing the workspace detaches restored checkout and artifact links (privatizing
    /// Git-free snapshots and removing legacy Git links) so SwiftPM never mutates the shared cache, so after validation
    /// finishes — whether it succeeded or failed — those links are restored.
    static func recordMissingPrebuilts(
        resolved: ResolvedPins,
        packageDir: URL,
        scratchDir: URL,
        cacheDir: URL,
        registryConfigurationPath: URL?,
        defaultRegistryURL: String?,
        disableSandbox: Bool,
        scmToRegistryTransformation: SCMToRegistryTransformation
    ) async throws {
        let prebuiltIdentity = "swift-syntax"
        func recordsPrebuilts() async throws -> Bool {
            try await WorkspaceRestorer.existingWorkspacePrebuilts(scratchDir: scratchDir).contains {
                ($0["identity"] as? String)?.lowercased() == prebuiltIdentity
            }
        }
        guard resolved.pins.contains(where: {
            PinKind.isSourceControl($0.kind) && $0.identity.lowercased() == prebuiltIdentity
        }),
            !(try await recordsPrebuilts())
        else { return }
        let restoredLinks = try await restoredWorkspaceLinks(in: scratchDir)
        do {
            try await assertResolvedFileUpToDate(
                packageDir: packageDir,
                scratchDir: scratchDir,
                cacheDir: cacheDir,
                registryConfigurationPath: registryConfigurationPath,
                defaultRegistryURL: defaultRegistryURL,
                disableSandbox: disableSandbox,
                scmToRegistryTransformation: scmToRegistryTransformation
            )
        } catch {
            if error is CancellationError { throw error }
            try Task.checkCancellation()
            try await relinkRestoredWorkspaceLinks(restoredLinks, scratchDir: scratchDir)
            // SwiftPM records prebuilts while it resolves, before the forced-lockfile check that can fail, for example on
            // a lockfile another Xcode wrote. This path doesn't force the lockfile, so only the prebuilts matter.
            if try await recordsPrebuilts() {
                Environment.debugHandler?(
                    "SwiftPM recorded swift-syntax's prebuilts, then failed to validate Package.resolved: \(error)"
                )
            } else {
                Environment.warningHandler?(
                    "could not record SwiftPM's prebuilts, so swift-syntax builds from source: \(error)"
                )
            }
            return
        }
        try await relinkRestoredWorkspaceLinks(restoredLinks, scratchDir: scratchDir)
    }

    private static func restoredWorkspaceLinks(in scratchDir: URL) async throws -> [(link: URL, destination: URL)] {
        var links: [(link: URL, destination: URL)] = []
        let checkouts = scratchDir.appendingPathComponent("checkouts")
        if try await fileSystem.exists(checkouts.absolutePath) {
            for checkout in try await fileSystem.contentsOfDirectory(at: checkouts) where fileSystem.isSymlink(checkout) {
                links.append((checkout, checkout.resolvingSymlinksInPath()))
            }
        }
        let artifacts = scratchDir.appendingPathComponent("artifacts")
        if try await fileSystem.exists(artifacts.absolutePath) {
            for package in try await fileSystem.contentsOfDirectory(at: artifacts)
                where fileSystem.isDirectoryAndNotSymlink(package)
            {
                for artifact in try await fileSystem.contentsOfDirectory(at: package) where fileSystem.isSymlink(artifact) {
                    links.append((artifact, artifact.resolvingSymlinksInPath()))
                }
            }
        }
        return links
    }

    private static func relinkRestoredWorkspaceLinks(
        _ restoredLinks: [(link: URL, destination: URL)],
        scratchDir: URL
    ) async throws {
        guard !restoredLinks.isEmpty else { return }
        let scratchLock = try await PathLock.acquire(at: scratchDir.appendingPathComponent(".swifterpm.lock"))
        defer { withExtendedLifetime(scratchLock) {} }
        let trash = ScratchTrash(scratchDir: scratchDir)
        do {
            for (link, destination) in restoredLinks {
                guard !fileSystem.isSymlink(link) else { continue }
                let exists = fileSystem.existsIncludingSymlinks(link)
                // Links into legacy shared Git checkouts are removed by `NativeWorkspace.prepare` so SwiftPM can
                // fetch a clean working copy; only put them back when SwiftPM left nothing in their place.
                if exists, fileSystem.existsIncludingSymlinks(destination.appendingPathComponent(".git")) {
                    continue
                }
                guard try await fileSystem.exists(destination.absolutePath) else { continue }
                if exists {
                    try await trash.discard(link)
                }
                let parent = link.deletingLastPathComponent()
                if !(try await fileSystem.exists(parent.absolutePath)) {
                    try await fileSystem.makeDirectory(at: parent.absolutePath, options: [.createTargetParentDirectories])
                }
                try await fileSystem.createSymbolicLink(from: link.absolutePath, to: destination.absolutePath)
            }
        } catch {
            await trash.purge()
            throw error
        }
        await trash.purge()
    }

    private static func normalizeLoadedResolvedFile(
        _ resolved: ResolvedPins,
        packageDir: URL,
        mirrors: MirrorConfig,
        writeResolvedFile: Bool
    ) async throws -> ResolvedPins {
        let normalized = resolved.normalizedForResolvedFile(mirrors: mirrors)
        if writeResolvedFile {
            try await ResolvedFile.write(packageDir: packageDir, resolved: normalized, mirrors: mirrors)
        }
        return normalized
    }

    static func dedupePinsByIdentity(_ pins: [ResolvedPin]) -> [ResolvedPin] {
        var order: [String] = []
        var chosen: [String: ResolvedPin] = [:]
        for pin in pins {
            let key = pin.identity.lowercased()
            if let existing = chosen[key] {
                if existing.state.version == nil, pin.state.version != nil {
                    chosen[key] = pin
                }
            } else {
                order.append(key)
                chosen[key] = pin
            }
        }
        return order.compactMap { chosen[$0] }
    }

    static func localSourceControlPackageLocation(_ location: String) async throws -> URL? {
        let url: URL
        if let fileURL = URL(string: location), fileURL.isFileURL {
            url = fileURL
        } else if location.isAbsoluteFilePath {
            url = URL(fileURLWithPath: location)
        } else {
            return nil
        }

        guard try await fileSystem.exists(url.appendingPathComponent("Package.swift").absolutePath) else {
            return nil
        }
        return url.syntacticallyStandardizedFileURL
    }

    static func sourceControlKind(location: String) async throws -> String {
        let local = try await localSourceControlPackageLocation(location)
        return local == nil ? "remoteSourceControl" : "localSourceControl"
    }

    private static func originHash(packageDir: URL) async throws -> String {
        // Matches SwiftPM's `computeResolvedFileOriginHash`: for our single-
        // package, no-extra-root-dependencies invocation shape, that function
        // reduces to sha256 over the root Package.swift bytes.
        Hashing.sha256Hex(
            try await fileSystem.readFile(
                at: packageDir.appendingPathComponent("Package.swift").absolutePath))
    }

    private static func packageToolsVersion(packageDir: URL) async throws -> (major: Int, minor: Int)? {
        let data = try await fileSystem.readFile(
            at: packageDir.appendingPathComponent("Package.swift").absolutePath)
        guard let firstLine = String(data: data, encoding: .utf8)?
            .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            .first
        else { return nil }
        let prefix = "swift-tools-version"
        guard let colon = firstLine.range(of: prefix),
              let version = firstLine[colon.upperBound...]
              .drop(while: { $0 == ":" || $0.isWhitespace })
              .split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
              .prefix(2)
              .map(String.init) as [String]?,
              version.count >= 2,
              let major = Int(version[0]),
              let minor = Int(version[1].prefix(while: { $0.isNumber }))
        else { return nil }
        return (major, minor)
    }

    private static func resolvedFileSchemaVersion(toolsVersion: (major: Int, minor: Int)?) -> Int {
        guard let toolsVersion else { return 3 }
        if toolsVersion.major > 5 || (toolsVersion.major == 5 && toolsVersion.minor > 9) {
            return 3
        }
        if toolsVersion.major == 5, toolsVersion.minor >= 6 {
            return 2
        }
        return 1
    }
}
