import Foundation

enum WorkspaceRestorer {
    private struct PackageContext {
        let packageRef: [String: String]
        let packagePath: URL
        let canonicalizeLocalBinaryPaths: Bool
        let manifestCacheFile: URL?

        func manifestLoadError(_ error: any Error) -> ToolError {
            let identity = packageRef["identity"] ?? packagePath.lastPathComponent
            return ToolError.message("failed to load the manifest for \(identity): \(error)")
        }
    }

    private struct BinaryArtifact {
        let path: URL
        let kind: [String: Any]
    }

    private struct WorkspaceArtifact: @unchecked Sendable {
        let value: [String: Any]
    }

    static func restorePackage(
        scratchDir: URL,
        packageDir: URL? = nil,
        cache: Cache,
        registryConfig: RegistryConfig,
        mirrors: MirrorConfig,
        resolved: ResolvedPins,
        progress: RestoreProgressReporter?,
        disableSandbox: Bool = false
    ) async throws {
        let scratchLock = try await PathLock.acquire(
            at: scratchDir.appendingPathComponent(".swifterpm.lock")
        )
        defer { withExtendedLifetime(scratchLock) {} }
        try await assertNoEditedDependencies(scratchDir: scratchDir)
        let checkouts = scratchDir.appendingPathComponent("checkouts")
        let registryDownloads = scratchDir.appendingPathComponent("registry/downloads")
        async let createCheckouts: Void = fileSystem.makeDirectory(
            at: checkouts.absolutePath, options: [.createTargetParentDirectories]
        )
        async let createRegistryDownloads: Void = fileSystem.makeDirectory(
            at: registryDownloads.absolutePath,
            options: [.createTargetParentDirectories]
        )
        _ = try await (createCheckouts, createRegistryDownloads)

        let sourcePins = resolved.pins.filter { PinKind.isSourceControl($0.kind) }
        let registryPins = resolved.pins.filter { PinKind.isRegistry($0.kind) }
        let skipped = resolved.pins.count - sourcePins.count - registryPins.count
        let trash = ScratchTrash(scratchDir: scratchDir)
        let sourceResults: [(String, URL)]
        let registryResults: [(String, URL)]
        do {
            (sourceResults, registryResults) = try await PhaseTiming.measure("restoring package sources") {
                async let restoredSources = restoreSourcePins(
                    sourcePins, checkouts: checkouts, cache: cache, mirrors: mirrors,
                    ownedCheckouts: resolved.nativeOwnedCheckouts, trash: trash
                )
                async let restoredRegistry = restoreRegistryPins(
                    registryPins,
                    scratchDir: scratchDir,
                    cache: cache,
                    registryConfig: registryConfig,
                    trash: trash
                )
                return try await (restoredSources, restoredRegistry)
            }

            try await PhaseTiming.measure("restoring binary artifacts") {
                try await restoreBinaryArtifacts(
                    scratchDir: scratchDir,
                    packageDir: packageDir,
                    cache: cache,
                    mirrors: mirrors,
                    resolved: resolved,
                    disableSandbox: disableSandbox,
                    progress: progress,
                    trash: trash
                )
            }
        } catch {
            await trash.purge()
            throw error
        }
        await trash.purge()

        guard let progress else { return }
        for (identity, source) in sourceResults {
            progress.restoredPackage(identity: identity, path: source.path)
        }
        for (identity, source) in registryResults {
            progress.restoredPackage(identity: identity, path: source.path)
        }
        progress.restoreSummary(
            sourceCount: sourceResults.count,
            sourcePath: checkouts.path,
            registryCount: registryResults.count,
            registryPath: registryDownloads.path,
            skipped: skipped
        )
    }

    private static func restoreBinaryArtifacts(
        scratchDir: URL,
        packageDir: URL?,
        cache: Cache,
        mirrors: MirrorConfig,
        resolved: ResolvedPins,
        disableSandbox: Bool,
        progress: RestoreProgressReporter?,
        trash: ScratchTrash
    ) async throws {
        let contexts = try await packageContexts(
            packageDir: packageDir,
            scratchDir: scratchDir,
            mirrors: mirrors,
            resolved: resolved,
            disableSandbox: disableSandbox
        )
        // Dump each manifest inside the per-context fan-out so packages with
        // zero binary targets short-circuit before paying for a manifest dump,
        // and downloads for fast-dumping packages start without waiting on
        // slower ones. Per-target downloads still run concurrently within each
        // context, preserving total parallelism on multi-package restores.
        try await ConcurrentTasks.forEach(contexts) { context in
            let manifest: Any
            do {
                manifest = try await ManifestLoader.dumpPackage(
                    packageDir: context.packagePath,
                    disableSandbox: disableSandbox,
                    cacheFile: context.manifestCacheFile
                )
            } catch {
                throw context.manifestLoadError(error)
            }
            let binaryTargets = try ManifestParser.binaryTargets(manifest)
            try await ConcurrentTasks.forEach(binaryTargets) { target in
                try await restoreBinaryArtifact(
                    target,
                    context: context,
                    scratchDir: scratchDir,
                    cache: cache,
                    mirrors: mirrors,
                    progress: progress,
                    trash: trash
                )
            }
        }
    }

    private static func restoreBinaryArtifact(
        _ target: ManifestBinaryTarget,
        context: PackageContext,
        scratchDir: URL,
        cache: Cache,
        mirrors: MirrorConfig,
        progress: RestoreProgressReporter?,
        trash: ScratchTrash
    ) async throws {
        let identity = context.packageRef["identity"] ?? target.name
        let checksum: String
        let materialize: (URL) async throws -> Void
        switch target.source {
        case let .remote(url, remoteChecksum):
            checksum = remoteChecksum
            materialize = { destination in
                try await downloadBinaryArtifact(
                    identity: identity,
                    targetName: target.name,
                    url: url,
                    downloadURL: mirrors.effectiveLocation(for: url),
                    checksum: remoteChecksum,
                    cache: cache,
                    destination: destination,
                    progress: progress
                )
            }
        case let .local(path):
            let artifactPath = binaryTargetPath(
                path,
                packagePath: context.packagePath,
                canonicalize: context.canonicalizeLocalBinaryPaths
            )
            guard artifactPath.pathExtension.lowercased() == "zip" else { return }
            let localChecksum = try Hashing.sha256Hex(fileAt: artifactPath)
            checksum = localChecksum
            materialize = { destination in
                try await extractBinaryArtifactArchive(
                    archivePath: artifactPath,
                    destination: destination,
                    checksum: localChecksum
                )
            }
        }
        let cachedArtifact = cache.binaryArtifactDirectory(
            identity: identity,
            targetName: target.name,
            checksum: checksum
        )
        let scratchArtifact = artifactDirectory(
            scratchDir: scratchDir,
            packageIdentity: identity,
            targetName: target.name
        )
        let link = {
            try await replaceScratchArtifact(source: cachedArtifact, destination: scratchArtifact, trash: trash)
        }
        if try await cache.withEntryInUse(
            namespace: "artifacts", cachedArtifact,
            isUsable: { try await cachedBinaryArtifactIsUsable(cachedArtifact, checksum: checksum) },
            body: link
        ) == nil {
            let lock = try await cache.lock(namespace: "artifacts", key: cachedArtifact.path)
            defer { withExtendedLifetime(lock) {} }
            if try await !cachedBinaryArtifactIsUsable(cachedArtifact, checksum: checksum) {
                try await materialize(cachedArtifact)
            }
            await Cache.markUsed(cachedArtifact)
            try await link()
        }
        progress?.restoredBinaryArtifact(
            identity: identity, target: target.name, path: cachedArtifact.path
        )
    }

    private static func replaceScratchArtifact(source: URL, destination: URL, trash: ScratchTrash) async throws {
        let lock = try await PathLock.acquire(
            at: destination.deletingLastPathComponent()
                .appendingPathComponent(".\(destination.lastPathComponent).lock")
        )
        defer { _ = lock }
        try await fileSystem.replaceWithSymlinkedDirectory(
            source: source,
            destination: destination,
            trash: trash
        )
    }

    private static func downloadBinaryArtifact(
        identity: String,
        targetName: String,
        url: String,
        downloadURL: String,
        checksum: String,
        cache: Cache,
        destination: URL,
        progress: RestoreProgressReporter?
    ) async throws {
        // Keyed on the manifest URL, so adding or changing a mirror keeps the cached archive;
        // the checksum already guarantees it holds the same bytes.
        let archivePath = cache.binaryArtifactArchivePath(
            url: url,
            checksum: checksum
        )
        // The archive is only an intermediate: it is deleted once extracted, so the cache keeps
        // the extracted artifact alone. One left behind by an older version or an interrupted
        // extraction has been verified by `validCachedBinaryArtifactArchive` and is extracted
        // directly. The lock spans the extraction because the archive goes away after it.
        let lock = try await cache.lock(namespace: "artifact-archives", key: archivePath.path)
        defer { _ = lock }
        if try await !validCachedBinaryArtifactArchive(
            archivePath,
            expectedChecksum: checksum
        ) {
            try? await fileSystem.removePath(archivePath)
            let remoteURL = try artifactURL(downloadURL)
            progress?.downloadingBinaryArtifact(identity: identity, target: targetName)
            let headers = try await HTTPClient.binaryArtifactHeaders(for: remoteURL)
            do {
                try await HTTPClient.download(url: remoteURL, destination: archivePath, headers: headers)
            } catch let error as HTTPClient.StatusError
                where [401, 403, 404].contains(error.statusCode) && headers["Authorization"] == nil
                && HTTPAuthorization.withholdsSourceControlToken(from: remoteURL)
            {
                let host = remoteURL.host ?? remoteURL.absoluteString
                let origin = remoteURL.port.map { $0 == 443 ? host : "\(host):\($0)" } ?? host
                throw ToolError.message(
                    "\(targetName): \(error). SWIFTPM_SOURCE_CONTROL_TOKEN was not sent to \(host): "
                        + "unlike native SwiftPM, SwifterPM sends it only over HTTPS to github.com, "
                        + "api.github.com and the hosts in \(HTTPAuthorization.sourceControlTokenHostsVariable). "
                        + "If this artifact needs a credential, add a netrc or keychain entry for \(host), "
                        + (remoteURL.scheme?.lowercased() == "https"
                            ? "or set \(HTTPAuthorization.sourceControlTokenHostsVariable)=\(origin) to send the token there."
                            : "or set \(HTTPAuthorization.sourceControlTokenHostsVariable)=* to send it to every host, as SwiftPM does.")
                )
            }

            let actualChecksum = try Hashing.sha256Hex(fileAt: archivePath)
            guard actualChecksum.caseInsensitiveCompare(checksum) == .orderedSame else {
                try? await fileSystem.removePath(archivePath)
                throw ToolError.message(
                    "\(targetName) checksum mismatch for \(remoteURL.absoluteString): "
                        + "expected \(checksum), got \(actualChecksum)"
                )
            }
        }

        try await extractBinaryArtifactArchive(
            archivePath: archivePath,
            destination: destination,
            checksum: checksum
        )
        try? await fileSystem.removePath(archivePath)
    }

    private static func validCachedBinaryArtifactArchive(
        _ archivePath: URL,
        expectedChecksum: String
    ) async throws -> Bool {
        guard try await fileSystem.exists(archivePath.absolutePath) else {
            return false
        }
        let actualChecksum = try Hashing.sha256Hex(fileAt: archivePath)
        if actualChecksum.caseInsensitiveCompare(expectedChecksum) == .orderedSame {
            return true
        }
        try? await fileSystem.removePath(archivePath)
        return false
    }

    private static func extractBinaryArtifactArchive(
        archivePath: URL,
        destination: URL,
        checksum: String
    ) async throws {
        try await extractZip(
            archivePath,
            to: destination,
            isUsable: { try await cachedBinaryArtifactIsUsable($0, checksum: checksum) }
        ) { extracted in
            // Strip the macOS resource-fork sidecar that Finder-zipped archives carry. It
            // contains a shadow copy of each bundle (no Info.plist) which downstream scanners
            // would otherwise pick up and reject as a malformed xcframework.
            try await removeResourceForkDirectories(in: extracted)
            if try await shouldStripFirstLevel(
                archiveDirectory: extracted,
                acceptableExtensions: ["artifactbundle", "xcframework"]
            ) {
                try await fileSystem.flattenSingleDirectory(extracted)
            }
            guard try await binaryArtifact(in: extracted) != nil else {
                throw ToolError.message("\(archivePath.lastPathComponent) has no binary artifact")
            }
            try await fileSystem.atomicWrite(
                checksum, to: extracted.appendingPathComponent(binaryArtifactChecksumMarkerFilename)
            )
        }
    }

    /// Unzips `archive` into a temporary directory next to `destination` and moves the result into place, holding
    /// `destination`'s lock so concurrent restores neither extract it twice nor see it half written. `prepare` adjusts
    /// the unzipped contents first. Does nothing when `isUsable` accepts what `destination` already holds.
    static func extractZip(
        _ archive: URL,
        to destination: URL,
        isUsable: (URL) async throws -> Bool,
        prepare: (URL) async throws -> Void = { _ in }
    ) async throws {
        try await fileSystem.makeDirectory(
            at: destination.deletingLastPathComponent().absolutePath,
            options: [.createTargetParentDirectories]
        )
        let lock = try await PathLock.acquire(
            at: destination.deletingLastPathComponent()
                .appendingPathComponent(".\(destination.lastPathComponent).lock")
        )
        defer { _ = lock }
        if try await isUsable(destination) {
            return
        }

        let temp = try await fileSystem.temporaryDirectory(
            in: destination.deletingLastPathComponent()
        )

        do {
            try await SystemProcess.run(
                "/usr/bin/unzip",
                ["-q", archive.path, "-d", temp.path]
            )
            try await prepare(temp)

            if try await fileSystem.exists(destination.absolutePath) {
                try await fileSystem.removePath(destination)
            }
            try await fileSystem.makeDirectory(
                at: destination.absolutePath,
                options: [.createTargetParentDirectories]
            )
            let entries = try await fileSystem.contentsOfDirectory(at: temp)
            for entry in entries {
                try await fileSystem.move(
                    from: entry.absolutePath,
                    to: destination.appendingPathComponent(entry.lastPathComponent).absolutePath,
                    options: []
                )
            }
            try? await fileSystem.removePath(temp)
        } catch {
            try? await fileSystem.removePath(temp)
            throw error
        }
    }

    private static let binaryArtifactChecksumMarkerFilename = ".swifterpm-artifact-sha"

    private static func cachedBinaryArtifactIsUsable(_ directory: URL, checksum: String) async throws -> Bool {
        guard try await binaryArtifact(in: directory) != nil else { return false }
        let marker = directory.appendingPathComponent(binaryArtifactChecksumMarkerFilename)
        guard try await fileSystem.exists(marker.absolutePath) else { return false }
        let recorded = String(decoding: try await fileSystem.readFile(at: marker.absolutePath), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return recorded.caseInsensitiveCompare(checksum) == .orderedSame
    }

    private static func artifactURL(_ value: String) throws -> URL {
        guard let url = URL(string: value) else {
            throw ToolError.message("invalid binary artifact URL: \(value)")
        }
        return url
    }

    private static func packageContexts(
        packageDir: URL?,
        scratchDir: URL,
        mirrors: MirrorConfig,
        resolved: ResolvedPins,
        disableSandbox: Bool
    ) async throws -> [PackageContext] {
        var contexts: [PackageContext] = []

        if let packageDir {
            contexts.append(
                PackageContext(
                    packageRef: rootPackageRef(packageDir),
                    packagePath: packageDir,
                    canonicalizeLocalBinaryPaths: true,
                    manifestCacheFile: nil
                )
            )
            let manifest = try await ManifestLoader.dumpPackage(
                packageDir: packageDir,
                disableSandbox: disableSandbox
            )
            for localPackage in try await ManifestFileSystemDependencyGraph.collect(
                rootPackageDir: packageDir,
                rootManifest: manifest,
                disableSandbox: disableSandbox
            ) {
                contexts.append(
                    PackageContext(
                        packageRef: fileSystemPackageRef(
                            localPackage.dependency,
                            packagePath: localPackage.packagePath,
                            name: ManifestParser.packageName(localPackage.manifest)
                        ),
                        packagePath: localPackage.packagePath,
                        canonicalizeLocalBinaryPaths: true,
                        manifestCacheFile: ManifestLoader.localCacheFilePath(
                            rootPackageDir: packageDir, packageDir: localPackage.packagePath
                        )
                    )
                )
            }
        }

        // Each `packageRef` here shells out to `swift package dump-package` for
        // its pin, so walking the pins serially puts N cold manifest compiles
        // end to end before any of the concurrent work below starts. Fan out at
        // the same limit `PackageInfoCacheWriter` already uses for the identical
        // operation; `ConcurrentTasks.map` preserves input order, which the
        // workspace state depends on.
        let pinnedPackages = resolved.pins.filter {
            PinKind.isSourceControl($0.kind) || PinKind.isRegistry($0.kind)
        }
        let registryPaths = try await RegistryDownloadPaths(pins: pinnedPackages, scratchDir: scratchDir)
        contexts.append(
            contentsOf: try await ConcurrentTasks.map(pinnedPackages) { pin in
                let packagePath = try packagePathForPin(
                    scratchDir: scratchDir, pin: pin, mirrors: mirrors, registryPaths: registryPaths
                )
                return PackageContext(
                    packageRef: try await packageRef(
                        pin,
                        mirrors: mirrors,
                        packagePath: packagePath,
                        disableSandbox: disableSandbox
                    ),
                    packagePath: packagePath,
                    canonicalizeLocalBinaryPaths: false,
                    manifestCacheFile: nil
                )
            }
        )

        return contexts
    }

    private static func rootPackageRef(_ packageDir: URL) -> [String: String] {
        let canonical = PathCanonicalizer.realpath(packageDir)
        return [
            "identity": canonical.lastPathComponent.lowercased(),
            "kind": "root",
            "location": canonical.path,
            "name": canonical.lastPathComponent,
        ]
    }

    private static func fileSystemPackageRef(
        _ dependency: ManifestFileSystemDependency,
        packagePath: URL,
        name: String? = nil
    )
        -> [String: String]
    {
        [
            "identity": dependency.identity,
            "kind": "fileSystem",
            "location": packagePath.path,
            "name": name ?? dependency.name,
        ]
    }

    private static func packageRef(_ pin: ResolvedPin, mirrors: MirrorConfig) throws -> [String: String] {
        if PinKind.isRegistry(pin.kind) {
            return [
                "identity": pin.identity,
                "kind": "registry",
                "location": pin.identity,
                "name": pin.identity,
            ]
        }
        return [
            "identity": pin.identity,
            "kind": pin.kind,
            "location": mirrors.effectiveLocation(of: pin),
            "name": PinKind.checkoutDirectoryName(pin, mirrors: mirrors),
        ]
    }

    private static func packageRef(
        _ pin: ResolvedPin,
        mirrors: MirrorConfig,
        packagePath: URL,
        disableSandbox: Bool
    ) async throws -> [String: String] {
        var ref = try packageRef(pin, mirrors: mirrors)
        guard PinKind.isSourceControl(pin.kind) else {
            return ref
        }
        let manifestPath = packagePath.appendingPathComponent("Package.swift")
        guard try await fileSystem.exists(manifestPath.absolutePath) else {
            return ref
        }

        let manifest = try await ManifestLoader.dumpPackage(
            packageDir: packagePath,
            disableSandbox: disableSandbox
        )
        if let name = ManifestParser.packageName(manifest) {
            ref["name"] = name
        }
        return ref
    }

    private static func artifactDirectory(
        scratchDir: URL,
        packageIdentity: String,
        targetName: String
    ) -> URL {
        scratchDir
            .appendingPathComponent("artifacts")
            .appendingPathComponent(SafePathComponent.make(packageIdentity))
            .appendingPathComponent(SafePathComponent.make(targetName))
    }

    private static func binaryTargetPath(
        _ path: String,
        packagePath: URL,
        canonicalize: Bool
    ) -> URL {
        let artifactPath: URL
        if path.hasPrefix("/") {
            artifactPath = URL(fileURLWithPath: path)
        } else {
            artifactPath = packagePath
                .appendingPathComponent(path)
                .syntacticallyStandardizedFileURL
        }
        return canonicalize ? PathCanonicalizer.realpath(artifactPath) : artifactPath
    }

    private static func packagePathForPin(
        scratchDir: URL,
        pin: ResolvedPin,
        mirrors: MirrorConfig,
        registryPaths: RegistryDownloadPaths
    ) throws -> URL {
        if PinKind.isRegistry(pin.kind) {
            return try scratchDir
                .appendingPathComponent("registry/downloads")
                .appendingPathComponent(registryPaths.subpath(for: pin))
        }
        return scratchDir
            .appendingPathComponent("checkouts")
            .appendingPathComponent(PinKind.checkoutDirectoryName(pin, mirrors: mirrors))
    }

    private static func binaryArtifact(in directory: URL) async throws -> BinaryArtifact? {
        let artifacts = try await binaryArtifacts(in: directory)
        return artifacts.last
    }

    private static func binaryArtifacts(in directory: URL) async throws -> [BinaryArtifact] {
        guard try await fileSystem.exists(directory.absolutePath) else { return [] }
        // Follows symlinks, unlike the traversal guard below, because `directory`
        // here is a path a manifest named explicitly.
        //
        // How we materialise a cached package decides whether that path is a
        // symlink. `replaceWithRegistryDownloadDirectory` gives a registry download
        // a real package root whose entries are individually symlinked into the
        // shared source cache, so a root-level `.binaryTarget(path: "Foo.xcframework")`
        // is itself a symlink. `replaceWithCachedDirectory` symlinks a source-control
        // checkout as one whole tree, so the same declaration resolves through the
        // parent link to a real directory and lstat accepts it. Classifying the
        // registry case with lstat dropped the artifact from the workspace state, and
        // the generated project then referenced a target that no longer existed.
        //
        // CI copies rather than symlinks (`shouldCopyCachedDirectories`), which is
        // why this only ever reproduced locally.
        if fileSystem.isDirectoryFollowingSymlinks(directory) {
            if directory.pathExtension == "xcframework" {
                return [BinaryArtifact(path: directory, kind: ["xcframework": [:]])]
            }
            if directory.pathExtension == "artifactbundle" {
                return [BinaryArtifact(path: directory, kind: await artifactsArchiveKind(bundle: directory))]
            }
        }
        var result: [BinaryArtifact] = []
        let entries = try await fileSystem.contentsOfDirectory(at: directory)
        for entry in entries.sorted(by: { $0.path < $1.path }) {
            guard fileSystem.isDirectoryAndNotSymlink(entry) else { continue }
            if entry.lastPathComponent == "__MACOSX" { continue }
            if entry.pathExtension == "xcframework" {
                result.append(BinaryArtifact(path: entry, kind: ["xcframework": [:]]))
            } else if entry.pathExtension == "artifactbundle" {
                result.append(BinaryArtifact(path: entry, kind: await artifactsArchiveKind(bundle: entry)))
            } else {
                let nestedArtifacts = try await binaryArtifacts(in: entry)
                result.append(contentsOf: nestedArtifacts)
            }
        }
        return result
    }

    /// SwiftPM 6.2+ migrates the legacy `artifactsArchive` kind to a bundle with no
    /// artifact types, so it no longer treats an executable bundle as executable and
    /// fails the build. Record the types from `info.json` the way SwiftPM's own resolve does.
    private static func artifactsArchiveKind(bundle: URL) async -> [String: Any] {
        var types: [String] = []
        if let data = try? await fileSystem.readFile(at: bundle.appendingPathComponent("info.json").absolutePath),
           let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let artifacts = info["artifacts"] as? [String: Any]
        {
            types = artifacts.sorted { $0.key < $1.key }.compactMap {
                ($0.value as? [String: Any])?["type"] as? String
            }
        }
        return ["typedArtifactsArchive": ["_0": types]]
    }

    private static func removeResourceForkDirectories(in directory: URL) async throws {
        let entries = try await fileSystem.contentsOfDirectory(at: directory)
        for entry in entries where entry.lastPathComponent == "__MACOSX" {
            try await fileSystem.removePath(entry)
        }
    }

    private static func shouldStripFirstLevel(
        archiveDirectory: URL,
        acceptableExtensions: Set<String>
    ) async throws -> Bool {
        var subdirectories: [URL] = []
        for entry in try await fileSystem.contentsOfDirectory(at: archiveDirectory) {
            if fileSystem.isDirectoryAndNotSymlink(entry) {
                subdirectories.append(entry)
            }
        }
        guard subdirectories.count == 1, let rootDirectory = subdirectories.first else {
            return false
        }
        if acceptableExtensions.contains(rootDirectory.pathExtension.lowercased()) {
            return false
        }
        for entry in try await fileSystem.contentsOfDirectory(at: rootDirectory) {
            if acceptableExtensions.contains(entry.pathExtension.lowercased()) {
                return true
            }
        }
        return false
    }

    private static func restoreSourcePins(
        _ pins: [ResolvedPin],
        checkouts: URL,
        cache: Cache,
        mirrors: MirrorConfig,
        ownedCheckouts: Set<String>,
        trash: ScratchTrash
    ) async throws -> [(String, URL)] {
        let results = try await ConcurrentTasks.map(pins) { pin in
            let location = mirrors.effectiveLocation(of: pin)
            do {
                let checkout = checkouts.appendingPathComponent(
                    PinKind.checkoutDirectoryName(pin, mirrors: mirrors)
                )
                let cached = try cache.sourcePath(pin: pin)
                let owned = ownedCheckouts.contains(checkout.lastPathComponent)
                if try await cache.withEntryInUse(
                    namespace: "sources", cached,
                    isUsable: { fileSystem.existsIncludingSymlinks(cached.appendingPathComponent(".git")) },
                    body: {
                        try await restoreLegacyGitSource(
                            source: cached, checkout: checkout, pin: pin, location: location, owned: owned
                        )
                    }
                ) != nil {
                    return (pin.identity, checkout)
                }
                let source = try await ensureSource(cache: cache, pin: pin, location: location) { source in
                    try await assertCheckoutCanBeReplaced(checkout, revision: pin.revision(), owned: owned)
                    try await fileSystem.replaceWithSymlinkedDirectory(
                        source: source, destination: checkout, trash: trash
                    )
                    return source
                }
                return (pin.identity, source)
            } catch {
                throw sourceRestoreError(pin: pin, location: location, error: error)
            }
        }
        return results.sorted { $0.0 < $1.0 }
    }

    /// Publishes pinned Git objects, never the mutable native work tree or its index.
    /// Legacy shared Git entries are left in place; their replacement is workspace-local.
    static func cacheNativeSourceCheckouts(
        scratchDir: URL,
        cache: Cache,
        mirrors: MirrorConfig,
        resolved: ResolvedPins
    ) async throws {
        let scratchLock = try await PathLock.acquire(at: scratchDir.appendingPathComponent(".swifterpm.lock"))
        defer { withExtendedLifetime(scratchLock) {} }
        try await assertNoEditedDependencies(scratchDir: scratchDir)
        let checkouts = scratchDir.appendingPathComponent("checkouts")
        try await ConcurrentTasks.forEach(resolved.pins.filter { PinKind.isSourceControl($0.kind) }) { pin in
            let checkout = checkouts.appendingPathComponent(
                PinKind.checkoutDirectoryName(pin, mirrors: mirrors)
            )
            guard fileSystem.isDirectoryAndNotSymlink(checkout),
                  try await cachedSourceIsUsable(checkout)
            else { return }

            let destination = try cache.sourcePath(pin: pin)
            let expectedRevision = try pin.revision()
            let owned = resolved.nativeOwnedCheckouts.contains(checkout.lastPathComponent)
            try await assertCheckoutCanBeReplaced(checkout, revision: expectedRevision, owned: owned)
            let lock = try await cache.lock(namespace: "sources", key: destination.path)
            defer { withExtendedLifetime(lock) {} }
            if !fileSystem.existsIncludingSymlinks(destination.appendingPathComponent(".git")),
               try await cachedSourceIsUsable(destination, expectedRevision: expectedRevision)
            {
                await Cache.markUsed(destination)
                try await replaceNativeCheckout(checkout, withCachedSource: destination)
                return
            }
            guard fileSystem.existsIncludingSymlinks(checkout.appendingPathComponent(".git")) else {
                // A Git-free private copy is usable, but is not an authoritative cache input.
                return
            }
            let staging = try await fileSystem.temporaryDirectory(in: destination.deletingLastPathComponent())
            let snapshot = staging.appendingPathComponent("package")
            do {
                do {
                    try await PinnedSourceSnapshot.write(
                        from: checkout, revision: expectedRevision, to: snapshot, staging: staging
                    )
                    guard try await cachedSourceIsUsable(snapshot) else {
                        throw ToolError.message("incomplete source snapshot for \(pin.identity)")
                    }
                } catch {
                    try? await fileSystem.removePath(staging)
                    FileHandle.standardError
                        .write(
                            Data(
                                "warning: keeping native checkout for \(pin.identity); could not cache pinned sources: \(error)\n"
                                    .utf8
                            )
                        )
                    return
                }
                try await writeSourceRevisionMarker(directory: snapshot, revision: expectedRevision)
                if fileSystem.existsIncludingSymlinks(destination.appendingPathComponent(".git")) {
                    let privateStaging = try await fileSystem.temporaryDirectory(in: checkout.deletingLastPathComponent())
                    do {
                        let privateSnapshot = privateStaging.appendingPathComponent("package")
                        if pin.kind == "localSourceControl" {
                            try await PinnedSourceSnapshot.writeLocalWorkingCopy(
                                from: checkout.path,
                                origin: mirrors.effectiveLocation(of: pin),
                                revision: expectedRevision,
                                to: privateSnapshot
                            )
                            try await writeSourceRevisionMarker(directory: privateSnapshot, revision: expectedRevision)
                        } else {
                            try await fileSystem.copyPrivately(source: snapshot, destination: privateSnapshot)
                        }
                        try await fileSystem.replaceWithStagedItem(source: privateSnapshot, destination: checkout)
                        try await fileSystem.removePath(privateStaging)
                    } catch {
                        try? await fileSystem.removePath(privateStaging)
                        throw error
                    }
                } else {
                    if try await fileSystem.exists(destination.absolutePath) {
                        try await fileSystem.removePath(destination)
                    }
                    try await fileSystem.move(from: snapshot.absolutePath, to: destination.absolutePath)
                    await Cache.markUsed(destination)
                    try await replaceNativeCheckout(checkout, withCachedSource: destination)
                }
                try await fileSystem.removePath(staging)
            } catch {
                try? await fileSystem.removePath(staging)
                throw error
            }
        }
    }

    private static func replaceNativeCheckout(_ checkout: URL, withCachedSource source: URL) async throws {
        let staging = try await fileSystem.temporaryDirectory(in: checkout.deletingLastPathComponent())
        do {
            let replacement = staging.appendingPathComponent("checkout")
            try await fileSystem.replaceWithCachedDirectory(source: source, destination: replacement)
            try await fileSystem.replaceWithStagedItem(source: replacement, destination: checkout)
            try? await fileSystem.removePath(staging)
        } catch {
            try? await fileSystem.removePath(staging)
            throw error
        }
    }

    private static func restoreLegacyGitSource(
        source: URL, checkout: URL, pin: ResolvedPin, location: String, owned: Bool
    ) async throws {
        let revision = try pin.revision()
        let preservesGitContext = pin.kind == "localSourceControl"
        if preservesGitContext, fileSystem.isDirectoryAndNotSymlink(checkout),
           fileSystem.existsIncludingSymlinks(checkout.appendingPathComponent(".git")),
           (try? await PinnedSourceSnapshot.isPristine(checkout, revision: revision)) == true
        { return }
        if !preservesGitContext, fileSystem.isDirectoryAndNotSymlink(checkout),
           !fileSystem.existsIncludingSymlinks(checkout.appendingPathComponent(".git")),
           try await cachedSourceIsUsable(checkout, expectedRevision: revision)
        {
            return
        }
        try await assertCheckoutCanBeReplaced(checkout, revision: revision, owned: owned)
        let staging = try await fileSystem.temporaryDirectory(in: checkout.deletingLastPathComponent())
        let snapshot = staging.appendingPathComponent("package")
        do {
            do {
                if preservesGitContext {
                    try await PinnedSourceSnapshot.writeLocalWorkingCopy(
                        from: source.path,
                        origin: location,
                        revision: revision,
                        to: snapshot
                    )
                } else {
                    try await PinnedSourceSnapshot.write(from: source, revision: revision, to: snapshot, staging: staging)
                }
            } catch {
                try await resetDirectory(snapshot)
                if preservesGitContext {
                    try await PinnedSourceSnapshot.writeLocalWorkingCopy(
                        from: location,
                        origin: location,
                        revision: revision,
                        to: snapshot
                    )
                } else {
                    try await fetchCheckout(pin: pin, location: location, destination: snapshot)
                }
            }
            try await writeSourceRevisionMarker(directory: snapshot, revision: revision)
            try await fileSystem.replaceWithStagedItem(source: snapshot, destination: checkout)
            try await fileSystem.removePath(staging)
        } catch {
            try? await fileSystem.removePath(staging)
            throw error
        }
    }

    private static func assertCheckoutCanBeReplaced(
        _ checkout: URL, revision: String, owned: Bool = false
    ) async throws {
        guard !owned, fileSystem.isDirectoryAndNotSymlink(checkout) else { return }
        if fileSystem.existsIncludingSymlinks(checkout.appendingPathComponent(".git")) {
            if (try? await PinnedSourceSnapshot.isPristine(checkout, revision: revision)) == true { return }
            if (try? await PinnedSourceSnapshot.canReplaceOlderCheckout(checkout, revision: revision)) == true { return }
        } else {
            let marker = checkout.appendingPathComponent(sourceRevisionMarkerFilename)
            if let data = try? await fileSystem.readFile(at: marker.absolutePath),
               !String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return
            }
        }
        throw ToolError.message(
            "preserving modified or unmanaged checkout at \(checkout.path); it may contain local edits or be a private copy of a damaged legacy cache entry. Move it aside to rebuild from pinned sources, or use an explicit local package override"
        )
    }

    private static func sourceRestoreError(pin: ResolvedPin, location: String, error: any Error) -> ToolError {
        let revision = (try? pin.revision()).map { " at \($0)" } ?? ""
        let mirror = location == pin.location ? "" : " (mirror of \(pin.location))"
        return ToolError.message(
            "failed to restore \(pin.identity) from \(location)\(mirror)\(revision): \(error)"
        )
    }

    private static func restoreRegistryPins(
        _ pins: [ResolvedPin],
        scratchDir: URL,
        cache: Cache,
        registryConfig: RegistryConfig,
        trash: ScratchTrash
    ) async throws -> [(String, URL)] {
        let registryPaths = try await RegistryDownloadPaths(pins: pins, scratchDir: scratchDir)
        let results = try await ConcurrentTasks.map(pins) { pin in
            let download = try scratchDir
                .appendingPathComponent("registry/downloads")
                .appendingPathComponent(registryPaths.subpath(for: pin))
            let source = try await ensureRegistrySource(
                cache: cache, registryConfig: registryConfig, pin: pin
            ) { source in
                try await fileSystem.replaceWithRegistryDownloadDirectory(
                    source: source, destination: download, trash: trash
                )
                return source
            }
            return (pin.identity, source)
        }
        return results.sorted { $0.0 < $1.0 }
    }

    /// Fetches `pin` from `location`, its mirror when one applies. The cache stays keyed on what
    /// Package.resolved records, so adding or changing a mirror keeps the cached sources; the
    /// revision already pins their contents.
    static func ensureSource(cache: Cache, pin: ResolvedPin, location: String) async throws -> URL {
        try await ensureSource(cache: cache, pin: pin, location: location) { $0 }
    }

    /// Runs `use` on the cached entry while it holds the entry's lock, so `CachePruner` cannot
    /// evict it before `use` has linked it into a checkout.
    static func ensureSource<T>(
        cache: Cache,
        pin: ResolvedPin,
        location: String,
        use: (URL) async throws -> T
    ) async throws -> T {
        let destination = try cache.sourcePath(pin: pin)
        let expectedRevision = try pin.revision()
        if let result = try await cache.withEntryInUse(
            namespace: "sources", destination,
            isUsable: { try await cachedSourceIsUsable(destination, expectedRevision: expectedRevision) },
            body: { try await use(destination) }
        ) {
            return result
        }

        let lock = try await cache.lock(namespace: "sources", key: destination.path)
        defer { withExtendedLifetime(lock) {} }
        if try await cachedSourceIsUsable(destination, expectedRevision: expectedRevision) {
            await Cache.markUsed(destination)
            return try await use(destination)
        }
        if try await fileSystem.exists(destination.absolutePath) {
            try await fileSystem.remove(destination.absolutePath)
        }
        let parent = destination.deletingLastPathComponent()
        try await fileSystem.makeDirectory(at: parent.absolutePath, options: [.createTargetParentDirectories])
        let temp = try await fileSystem.temporaryDirectory(in: parent)

        do {
            do {
                try await downloadSourceArchive(
                    cache: cache, pin: pin, location: location, destination: temp
                )
            } catch {
                try HTTPClient.requireFallbackAllowed(after: error)
                try await resetDirectory(temp)
                try await fetchCheckout(pin: pin, location: location, destination: temp)
            }

            try await writeSourceRevisionMarker(directory: temp, revision: expectedRevision)

            do {
                try await fileSystem.move(from: temp.absolutePath, to: destination.absolutePath, options: [])
            } catch {
                guard try await cachedSourceIsUsable(destination, expectedRevision: expectedRevision) else {
                    throw error
                }
                try? await fileSystem.remove(temp.absolutePath)
            }
        } catch {
            try? await fileSystem.remove(temp.absolutePath)
            throw error
        }
        await Cache.markUsed(destination)
        return try await use(destination)
    }

    static let sourceRevisionMarkerFilename = ".swifterpm-source-sha"

    private static func writeSourceRevisionMarker(directory: URL, revision: String) async throws {
        try await fileSystem.atomicWrite(
            revision, to: directory.appendingPathComponent(sourceRevisionMarkerFilename)
        )
    }

    private static func cachedSourceIsUsable(_ source: URL) async throws -> Bool {
        guard try await fileSystem.exists(
            source.appendingPathComponent("Package.swift").absolutePath
        ) else {
            return false
        }
        return try await submodulesAreMaterialized(in: source)
    }

    /// Verifies the checkout in `source` was written for `expectedRevision` by reading the
    /// `.swifterpm-source-sha` marker left behind at write time. A missing or mismatched marker
    /// treats the entry as a miss so the next resolve refetches instead of trusting a stale
    /// Package.swift. See `ensureSource` and `cacheNativeSourceCheckouts` for the writers.
    private static func cachedSourceIsUsable(_ source: URL, expectedRevision: String) async throws -> Bool {
        guard try await cachedSourceIsUsable(source) else {
            return false
        }
        let markerPath = source.appendingPathComponent(sourceRevisionMarkerFilename)
        guard try await fileSystem.exists(markerPath.absolutePath) else {
            return false
        }
        let markerData = try await fileSystem.readFile(at: markerPath.absolutePath)
        let recorded = String(decoding: markerData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard recorded == expectedRevision else {
            return false
        }
        return !fileSystem.existsIncludingSymlinks(source.appendingPathComponent(".git"))
    }

    private static func submodulesAreMaterialized(in source: URL) async throws -> Bool {
        for path in try await submodulePaths(in: source) {
            let submodule = source.appendingPathComponent(path)
            // A missing directory is acceptable. Native SPM does not initialize
            // submodules that are not referenced by the Swift package manifest.
            // Only an existing (but empty) submodule signals a partially
            // initialized checkout that should not be cached.
            guard try await fileSystem.exists(submodule.absolutePath) else {
                continue
            }
            guard fileSystem.isDirectoryAndNotSymlink(submodule) else {
                return false
            }
            let entries = try await fileSystem.contentsOfDirectory(at: submodule)
            if entries.allSatisfy({ $0.lastPathComponent == ".git" }) {
                return false
            }
        }
        return true
    }

    static func ensureRegistrySource(cache: Cache, registryConfig: RegistryConfig, pin: ResolvedPin)
        async throws -> URL
    {
        try await ensureRegistrySource(cache: cache, registryConfig: registryConfig, pin: pin) { $0 }
    }

    /// Runs `use` on the cached release while it holds the entry's lock; see `ensureSource`.
    static func ensureRegistrySource<T>(
        cache: Cache,
        registryConfig: RegistryConfig,
        pin: ResolvedPin,
        use: (URL) async throws -> T
    ) async throws -> T {
        let version = try pin.versionString()
        let archive = try await RegistryClient.sourceArchive(
            registryConfig: registryConfig,
            identity: pin.identity,
            version: version
        )
        let destination = cache.registrySourcePath(
            identity: pin.identity,
            version: version,
            registryURL: archive.registryURL.absoluteString
        )
        if let result = try await cache.withEntryInUse(
            namespace: "sources", destination,
            isUsable: { try await cachedRegistrySourceIsUsable(destination, expectedChecksum: archive.checksum) },
            body: { try await use(destination) }
        ) {
            return result
        }

        let lock = try await cache.lock(namespace: "sources", key: destination.path)
        defer { withExtendedLifetime(lock) {} }
        if try await cachedRegistrySourceIsUsable(destination, expectedChecksum: archive.checksum) {
            await Cache.markUsed(destination)
            return try await use(destination)
        }
        if try await fileSystem.exists(destination.absolutePath) {
            try await fileSystem.remove(destination.absolutePath)
        }
        let parent = destination.deletingLastPathComponent()
        try await fileSystem.makeDirectory(at: parent.absolutePath, options: [.createTargetParentDirectories])
        let temp = try await fileSystem.temporaryDirectory(in: parent)

        do {
            try await RegistryClient.downloadArchive(
                cache: cache,
                registryConfig: registryConfig,
                registryURL: archive.registryURL,
                identity: pin.identity,
                version: version,
                expectedChecksum: archive.checksum,
                destination: temp
            )

            try await writeRegistryChecksumMarker(directory: temp, checksum: archive.checksum)
            try await fileSystem.move(from: temp.absolutePath, to: destination.absolutePath, options: [])
        } catch {
            try? await fileSystem.remove(temp.absolutePath)
            try HTTPClient.requireFallbackAllowed(after: error)
            guard try await cachedRegistrySourceIsUsable(destination, expectedChecksum: archive.checksum) else {
                throw error
            }
        }
        await Cache.markUsed(destination)
        return try await use(destination)
    }

    /// Makes registry downloads created by native SwiftPM available to future SwifterPM
    /// installations, the way `cacheNativeSourceCheckouts` does for source-control checkouts.
    /// Without this a registry pin never reaches the cache, so `shouldUseNativeColdPath` would
    /// keep delegating to native SwiftPM on every later installation.
    ///
    /// Seeding is best effort: the marker records the checksum the registry declares for the
    /// release, which costs one metadata request per pin on an installation that has just
    /// resolved against that same registry. A pin whose checksum cannot be read is left alone
    /// rather than cached without one, so a later installation refetches instead of trusting
    /// an unidentified payload.
    static func cacheNativeRegistryDownloads(
        scratchDir: URL,
        cache: Cache,
        registryConfig: RegistryConfig,
        resolved: ResolvedPins
    ) async throws {
        let downloads = scratchDir.appendingPathComponent("registry/downloads")
        let registryPins = resolved.pins.filter { PinKind.isRegistry($0.kind) }
        let registryPaths = try await RegistryDownloadPaths(pins: registryPins, scratchDir: scratchDir)
        try await ConcurrentTasks.forEach(registryPins) { pin in
            let download = try downloads.appendingPathComponent(
                registryPaths.subpath(for: pin)
            )
            guard fileSystem.isDirectoryAndNotSymlink(download),
                  try await fileSystem.exists(
                      download.appendingPathComponent("Package.swift").absolutePath
                  )
            else { return }

            let version = try pin.versionString()
            guard let archive = try await HTTPClient.optionalResult({
                try await RegistryClient.sourceArchive(
                    registryConfig: registryConfig,
                    identity: pin.identity,
                    version: version
                )
            }) else { return }

            let destination = cache.registrySourcePath(
                identity: pin.identity,
                version: version,
                registryURL: archive.registryURL.absoluteString
            )
            if try await cache.withEntryInUse(
                namespace: "sources", destination,
                isUsable: { try await cachedRegistrySourceIsUsable(destination, expectedChecksum: archive.checksum) },
                body: {
                    try await fileSystem.replaceWithRegistryDownloadDirectory(
                        source: destination, destination: download
                    )
                }
            ) != nil {
                return
            }

            let lock = try await cache.lock(namespace: "sources", key: destination.path)
            defer { withExtendedLifetime(lock) {} }
            if try await cachedRegistrySourceIsUsable(destination, expectedChecksum: archive.checksum) {
                await Cache.markUsed(destination)
                try await fileSystem.replaceWithRegistryDownloadDirectory(
                    source: destination, destination: download
                )
                return
            }

            if try await fileSystem.exists(destination.absolutePath) {
                try await fileSystem.remove(destination.absolutePath)
            }

            try await writeRegistryChecksumMarker(directory: download, checksum: archive.checksum)
            try await fileSystem.move(from: download.absolutePath, to: destination.absolutePath)
            await Cache.markUsed(destination)
            do {
                try await fileSystem.replaceWithRegistryDownloadDirectory(
                    source: destination, destination: download
                )
            } catch {
                try? await fileSystem.remove(download.absolutePath)
                try? await fileSystem.move(from: destination.absolutePath, to: download.absolutePath)
                throw error
            }
        }
    }

    static let registryChecksumMarkerFilename = ".swifterpm-registry-checksum"

    private static func writeRegistryChecksumMarker(directory: URL, checksum: String) async throws {
        try await fileSystem.atomicWrite(
            checksum, to: directory.appendingPathComponent(registryChecksumMarkerFilename)
        )
    }

    /// Verifies the download in `source` was written for `expectedChecksum` by reading the
    /// `.swifterpm-registry-checksum` marker left behind at write time. The marker replaces the
    /// checksum the cache path used to carry, so the path stays probeable offline while a
    /// republished release still reads as a miss. See `ensureRegistrySource` and
    /// `cacheNativeRegistryDownloads` for the writers.
    static func cachedRegistrySourceIsUsable(
        _ source: URL,
        expectedChecksum: String
    ) async throws -> Bool {
        guard try await fileSystem.exists(
            source.appendingPathComponent("Package.swift").absolutePath
        ) else {
            return false
        }
        let markerPath = source.appendingPathComponent(registryChecksumMarkerFilename)
        guard try await fileSystem.exists(markerPath.absolutePath) else {
            return false
        }
        let markerData = try await fileSystem.readFile(at: markerPath.absolutePath)
        let recorded = String(decoding: markerData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return recorded.caseInsensitiveCompare(expectedChecksum) == .orderedSame
    }

    /// True when the cache holds a registry release for `pin`, judged without contacting the
    /// registry. `shouldUseNativeColdPath` uses this to decide whether the restoration path can
    /// serve the pin; the checksum is verified later, by `ensureRegistrySource`.
    static func cachedRegistrySourceExists(
        cacheRoot: URL,
        registryConfig: RegistryConfig,
        pin: ResolvedPin
    ) async throws -> Bool {
        let version = try pin.versionString()
        guard let registryURL = try? registryConfig.registryURL(for: pin.identity) else {
            return false
        }
        let destination = Cache.registrySourcePath(
            root: cacheRoot,
            identity: pin.identity,
            version: version,
            registryURL: registryURL.absoluteString
        )
        return try await fileSystem.exists(
            destination.appendingPathComponent(registryChecksumMarkerFilename).absolutePath
        )
    }

    private static func downloadSourceArchive(
        cache: Cache,
        pin: ResolvedPin,
        location: String,
        destination: URL
    ) async throws {
        if let repo = try? GitHubRepo(location: location), await GitHubAuth.hasSession() {
            try await downloadGitHubArchive(cache: cache, pin: pin, repo: repo, destination: destination)
            return
        }
        if let repo = try? GitLabRepo(location: location),
           await GitLabAuth.hasSession(for: repo)
        {
            try await downloadGitLabArchive(cache: cache, pin: pin, repo: repo, destination: destination)
            return
        }
        throw ToolError.message(
            "no authenticated source archive endpoint available for \(location)"
        )
    }

    private static func downloadGitHubArchive(
        cache: Cache,
        pin: ResolvedPin,
        repo: GitHubRepo,
        destination: URL
    ) async throws {
        let revision = try pin.revision()
        let archivePath = cache.archivePath(url: pin.location, revision: revision)
        // Deleted once extracted, like binary artifact archives; see `downloadBinaryArtifact`.
        let lock = try await cache.lock(namespace: "archives", key: archivePath.path)
        defer { withExtendedLifetime(lock) {} }
        if try !(await fileSystem.exists(archivePath.absolutePath)) {
            var headers = ["User-Agent": "swifterpm/0.1"]
            if let token = await GitHubAuth.token() {
                headers["Authorization"] = "Bearer \(token)"
            }
            let url = URL(
                string:
                "https://api.github.com/repos/\(repo.owner)/\(repo.repo)/tarball/\(revision)"
            )!
            try await HTTPClient.download(url: url, destination: archivePath, headers: headers)
        }

        try await SystemProcess.run(
            "/usr/bin/tar", ["-xzf", archivePath.path, "-C", destination.path]
        )
        try? await fileSystem.removePath(archivePath)
        try await fileSystem.flattenSingleDirectory(destination)
        try await rejectArchiveWithSubmodules(destination)
    }

    private static func downloadGitLabArchive(
        cache: Cache,
        pin: ResolvedPin,
        repo: GitLabRepo,
        destination: URL
    ) async throws {
        let revision = try pin.revision()
        let archivePath = cache.archivePath(url: pin.location, revision: revision)
        let lock = try await cache.lock(namespace: "archives", key: archivePath.path)
        defer { withExtendedLifetime(lock) {} }
        if try !(await fileSystem.exists(archivePath.absolutePath)) {
            try await GitLabAPI.downloadArchive(
                repo: repo, revision: revision, destination: archivePath
            )
        }

        try await SystemProcess.run(
            "/usr/bin/tar", ["-xzf", archivePath.path, "-C", destination.path]
        )
        try? await fileSystem.removePath(archivePath)
        try await fileSystem.flattenSingleDirectory(destination)
        try await rejectArchiveWithSubmodules(destination)
    }

    private static func fetchCheckout(
        pin: ResolvedPin,
        location fetchLocation: String,
        destination: URL
    ) async throws {
        let revision = try pin.revision()
        let isLocalSourceControlPackage =
            try await PackageResolver.localSourceControlPackageLocation(fetchLocation) != nil
        var attempts: [(candidate: String, error: any Error)] = []
        for location in SourceControlLocations.fetchCandidates(fetchLocation) {
            do {
                try await resetDirectory(destination)
                try await SystemProcess.run("/usr/bin/git", ["init", destination.path])
                try await SystemProcess.run(
                    "/usr/bin/git", ["-C", destination.path, "remote", "add", "origin", location]
                )
                // These repositories are stripped below; detached maintenance must not
                // keep creating and deleting objects while we remove their Git metadata.
                do {
                    try await SystemProcess.run(
                        "/usr/bin/git",
                        ["-C", destination.path, "fetch", "--no-auto-maintenance", "--depth=1", "--", "origin", revision],
                        environment: SystemProcess.nonInteractiveGitEnvironment
                    )
                } catch {
                    guard case let ToolError.message(message) = error,
                          message.contains("Server does not support shallow clients")
                    else {
                        throw error
                    }
                    try await SystemProcess.run(
                        "/usr/bin/git",
                        ["-C", destination.path, "fetch", "--no-auto-maintenance", "--", "origin", revision],
                        environment: SystemProcess.nonInteractiveGitEnvironment
                    )
                }
                try await SystemProcess.run(
                    "/usr/bin/git", ["-C", destination.path, "checkout", "--detach", "FETCH_HEAD"]
                )
                try await updateSubmodulesIfNeeded(
                    in: destination,
                    allowFileProtocol: isLocalSourceControlPackage
                )
                try await removeGitMetadata(in: destination)
                return
            } catch {
                attempts.append((location, error))
            }
        }
        throw GitFetchFailure.error(location: fetchLocation, attempts: attempts)
    }

    private static func removeGitMetadata(in source: URL) async throws {
        for path in try await submodulePaths(in: source) {
            let child = source.appendingPathComponent(path).syntacticallyStandardizedFileURL
            guard child.path.hasPrefix(source.syntacticallyStandardizedFileURL.path + "/"),
                  fileSystem.isDirectoryAndNotSymlink(child) else { continue }
            try await removeGitMetadata(in: child)
        }
        try await fileSystem.removePath(source.appendingPathComponent(".git"))
    }

    private static func updateSubmodulesIfNeeded(
        in destination: URL,
        allowFileProtocol: Bool
    ) async throws {
        guard try await !submodulePaths(in: destination).isEmpty else {
            return
        }
        var arguments = ["-C", destination.path, "-c", "maintenance.auto=false"]
        if allowFileProtocol {
            arguments.append(contentsOf: ["-c", "protocol.file.allow=always"])
        }
        arguments.append(contentsOf: ["submodule", "update", "--init", "--recursive"])
        try await SystemProcess.run(
            "/usr/bin/git",
            arguments,
            environment: SystemProcess.nonInteractiveGitEnvironment
        )
    }

    private static func submodulePaths(in source: URL) async throws -> [String] {
        let gitmodules = source.appendingPathComponent(".gitmodules")
        guard try await fileSystem.exists(gitmodules.absolutePath) else {
            return []
        }

        let output: String
        do {
            output = try await SystemProcess.output(
                "/usr/bin/git",
                ["config", "-f", gitmodules.path, "--get-regexp", #"submodule\..*\.path"#]
            )
        } catch {
            return []
        }

        return output.split(separator: "\n").compactMap { line in
            guard let separatorIndex = line.firstIndex(where: { $0.isWhitespace }) else {
                return nil
            }
            let path = String(line[line.index(after: separatorIndex)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return path.isEmpty ? nil : path
        }
    }

    private static func rejectArchiveWithSubmodules(_ destination: URL) async throws {
        if try await fileSystem.exists(destination.appendingPathComponent(".gitmodules").absolutePath) {
            throw ToolError.message(
                "\(destination.path) declares git submodules, which GitHub source archives do not include"
            )
        }
    }

    private static func resetDirectory(_ url: URL) async throws {
        if try await fileSystem.exists(url.absolutePath) {
            let entries = try await fileSystem.contentsOfDirectory(at: url)
            try await ConcurrentTasks.forEach(entries) { entry in
                try await fileSystem.removePath(entry)
            }
        }
        try await fileSystem.makeDirectory(at: url.absolutePath, options: [.createTargetParentDirectories])
    }

    static func assertNoEditedDependencies(scratchDir: URL) async throws {
        let path = scratchDir.appendingPathComponent("workspace-state.json")
        guard try await fileSystem.exists(path.absolutePath) else { return }
        let state = try JSONSerialization.jsonObject(with: await fileSystem.readFile(at: path.absolutePath)) as? [String: Any]
        let object = state?["object"] as? [String: Any]
        let dependencies = object?["dependencies"] as? [[String: Any]] ?? []
        if dependencies.contains(where: { ($0["state"] as? [String: Any])?["name"] as? String == "edited" }) {
            throw ToolError
                .message(
                    "preserving SwiftPM edited dependencies; use native SwiftPM (TUIST_USE_SWIFTERPM=0) or unedit them before using SwifterPM"
                )
        }
    }

    static func writeWorkspaceState(
        packageDir: URL,
        scratchDir: URL,
        mirrors: MirrorConfig,
        resolved: ResolvedPins,
        disableSandbox: Bool,
        sourceCacheDirectory: URL? = nil
    ) async throws {
        try await assertNoEditedDependencies(scratchDir: scratchDir)
        var dependencies: [[String: Any]] = []
        let registryPaths = try await RegistryDownloadPaths(pins: resolved.pins, scratchDir: scratchDir)

        for pin in resolved.pins {
            if PinKind.isSourceControl(pin.kind) {
                var checkoutState: [String: Any] = try ["revision": pin.revision()]
                if let branch = pin.state.branch { checkoutState["branch"] = branch }
                if let version = pin.state.version { checkoutState["version"] = version }
                let ref = try await packageRef(
                    pin,
                    mirrors: mirrors,
                    packagePath: packagePathForPin(
                        scratchDir: scratchDir, pin: pin, mirrors: mirrors, registryPaths: registryPaths
                    ),
                    disableSandbox: disableSandbox
                )
                dependencies.append([
                    "basedOn": NSNull(),
                    "packageRef": ref,
                    "state": [
                        "checkoutState": checkoutState,
                        "name": "sourceControlCheckout",
                    ],
                    "subpath": PinKind.checkoutDirectoryName(pin, mirrors: mirrors),
                ])
            } else if PinKind.isRegistry(pin.kind) {
                let ref = try packageRef(pin, mirrors: mirrors)
                var state: [String: Any] = try [
                    "name": "registryDownload",
                    "version": pin.versionString(),
                ]
                // SwiftPM rebuilds every Package.resolved pin from workspace state, taking
                // `originalLocation` from `scmUrl`.
                if let originalLocation = pin.originalLocation {
                    state["scmUrl"] = originalLocation
                }
                try dependencies.append([
                    "basedOn": NSNull(),
                    "packageRef": ref,
                    "state": state,
                    "subpath": registryPaths.subpath(for: pin),
                ])
            }
        }

        let manifest = try await ManifestLoader.dumpPackage(
            packageDir: packageDir, disableSandbox: disableSandbox
        )
        let localPackages = try await ManifestFileSystemDependencyGraph.collect(
            rootPackageDir: packageDir,
            rootManifest: manifest,
            disableSandbox: disableSandbox
        )
        for localPackage in localPackages {
            let ref = fileSystemPackageRef(
                localPackage.dependency,
                packagePath: localPackage.packagePath,
                name: ManifestParser.packageName(localPackage.manifest)
            )
            dependencies.append([
                "basedOn": NSNull(),
                "packageRef": ref,
                "state": [
                    "name": "fileSystem",
                    "path": localPackage.packagePath.path,
                ],
                "subpath": localPackage.dependency.identity,
            ])
        }
        dependencies.sort { jsonPackageIdentity($0) < jsonPackageIdentity($1) }

        var artifacts = try await workspaceArtifacts(
            packageDir: packageDir,
            scratchDir: scratchDir,
            mirrors: mirrors,
            resolved: resolved,
            disableSandbox: disableSandbox
        )
        artifacts.sort {
            let lhs = "\(jsonPackageIdentity($0))|\($0["targetName"] as? String ?? "")"
            let rhs = "\(jsonPackageIdentity($1))|\($1["targetName"] as? String ?? "")"
            return lhs < rhs
        }

        // Both steps need the toolchain's prebuilt name, and neither does for most graphs: probe it once, lazily.
        var probedPrebuiltName: String??
        func prebuiltName() async throws -> String? {
            if let probedPrebuiltName { return probedPrebuiltName }
            let name = try await WorkspacePrebuilts.nameProbe(packageDir)
            probedPrebuiltName = .some(name)
            return name
        }
        let (carriedOverPrebuilts, droppedPrebuilts) = try await WorkspacePrebuilts.partitioned(
            existingWorkspacePrebuilts(scratchDir: scratchDir),
            pins: resolved.pins,
            scratchDir: scratchDir,
            name: prebuiltName
        )
        let restoredPrebuilts = if let sourceCacheDirectory {
            try await WorkspacePrebuilts.restoredFromCache(
                pins: resolved.pins,
                recorded: carriedOverPrebuilts,
                mirrors: mirrors,
                scratchDir: scratchDir,
                cacheDir: sourceCacheDirectory,
                name: prebuiltName
            )
        } else {
            [[String: Any]]()
        }
        // A dropped entry that the cache replaced costs nothing, so only the others are worth a warning.
        WorkspacePrebuilts.warnAboutDropped(droppedPrebuilts.filter { dropped in
            !restoredPrebuilts.contains {
                $0["identity"] as? String == dropped["identity"] as? String
                    && $0["libraryName"] as? String == dropped["libraryName"] as? String
            }
        })

        let state: [String: Any] = [
            "object": [
                "artifacts": artifacts,
                "dependencies": dependencies,
                "prebuilts": carriedOverPrebuilts + restoredPrebuilts,
            ],
            "version": 7,
        ]
        try await fileSystem.makeDirectory(at: scratchDir.absolutePath, options: [.createTargetParentDirectories])
        try await fileSystem.atomicWrite(
            JSONFormatter.prettyData(state),
            to: scratchDir.appendingPathComponent("workspace-state.json")
        )
        var retainedPackages = try resolved.pins.map {
            try packagePathForPin(scratchDir: scratchDir, pin: $0, mirrors: mirrors, registryPaths: registryPaths)
        } + localPackages.map(\.packagePath)
        if let sourceCacheDirectory {
            retainedPackages += resolved.pins.compactMap { try? Cache.sourcePath(root: sourceCacheDirectory, pin: $0) }
        }
        try? await ManifestCache.prune(scratchDirectory: scratchDir, keeping: retainedPackages)
    }

    static func existingWorkspacePrebuilts(scratchDir: URL) async throws -> [[String: Any]] {
        let statePath = scratchDir.appendingPathComponent("workspace-state.json")
        guard try await fileSystem.exists(statePath.absolutePath) else { return [] }

        let state = try JSONSerialization.jsonObject(
            with: await fileSystem.readFile(at: statePath.absolutePath)
        ) as? [String: Any]
        let object = state?["object"] as? [String: Any]

        return (object?["prebuilts"] as? [[String: Any]])?.map(sanitizeWorkspacePrebuilt) ?? []
    }

    private static func sanitizeWorkspacePrebuilt(_ prebuilt: [String: Any]) -> [String: Any] {
        var sanitized = prebuilt
        if let path = prebuilt["path"] as? String {
            sanitized["path"] = sanitizedWorkspaceStatePath(path)
        }
        if let checkoutPath = prebuilt["checkoutPath"] as? String {
            sanitized["checkoutPath"] = sanitizedWorkspaceStatePath(checkoutPath)
        }
        if let includePath = prebuilt["includePath"] as? [String] {
            sanitized["includePath"] = includePath.map(sanitizedWorkspaceStatePath)
        }
        return sanitized
    }

    private static func sanitizedWorkspaceStatePath(_ path: String) -> String {
        String(path.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
    }

    private static func workspaceArtifacts(
        packageDir: URL,
        scratchDir: URL,
        mirrors: MirrorConfig,
        resolved: ResolvedPins,
        disableSandbox: Bool
    ) async throws -> [[String: Any]] {
        let contexts = try await packageContexts(
            packageDir: packageDir,
            scratchDir: scratchDir,
            mirrors: mirrors,
            resolved: resolved,
            disableSandbox: disableSandbox
        )
        let artifactGroups = try await ConcurrentTasks.map(contexts) { context -> [WorkspaceArtifact] in
            guard try await fileSystem.exists(
                context.packagePath.appendingPathComponent("Package.swift").absolutePath
            ) else { return [] }

            let manifest = try await ManifestLoader.dumpPackage(
                packageDir: context.packagePath,
                disableSandbox: disableSandbox,
                cacheFile: context.manifestCacheFile
            )
            let targetArtifacts = try await ConcurrentTasks.map(
                try ManifestParser.binaryTargets(manifest)
            ) { target in
                try await workspaceArtifact(
                    target,
                    context: context,
                    scratchDir: scratchDir
                )
            }
            return targetArtifacts.compactMap { $0 }
        }
        return artifactGroups.flatMap { $0 }.map(\.value)
    }

    private static func workspaceArtifact(
        _ target: ManifestBinaryTarget,
        context: PackageContext,
        scratchDir: URL
    ) async throws -> WorkspaceArtifact? {
        let identity = context.packageRef["identity"] ?? target.name
        let artifact: BinaryArtifact
        let source: [String: Any]

        switch target.source {
        case let .remote(url, checksum):
            let directory = artifactDirectory(
                scratchDir: scratchDir,
                packageIdentity: identity,
                targetName: target.name
            )
            guard let restored = try await binaryArtifact(in: directory) else {
                throw ToolError.message("\(target.name) binary artifact has not been restored")
            }
            artifact = restored
            source = [
                "checksum": checksum,
                "type": "remote",
                "url": url,
            ]
        case let .local(path):
            let localPath = binaryTargetPath(
                path,
                packagePath: context.packagePath,
                canonicalize: context.canonicalizeLocalBinaryPaths
            )
            if localPath.pathExtension.lowercased() == "zip" {
                let directory = artifactDirectory(
                    scratchDir: scratchDir,
                    packageIdentity: identity,
                    targetName: target.name
                )
                guard let restored = try await binaryArtifact(in: directory) else {
                    throw ToolError.message("\(target.name) local binary archive has not been extracted")
                }
                artifact = restored
                source = try [
                    "checksum": Hashing.sha256Hex(fileAt: localPath),
                    "type": "local",
                ]
            } else {
                guard let local = try await binaryArtifact(in: localPath) else {
                    return nil
                }
                artifact = local
                source = ["type": "local"]
            }
        }

        return WorkspaceArtifact(
            value: [
                "kind": artifact.kind,
                "packageRef": context.packageRef,
                "path": artifact.path.path,
                "source": source,
                "targetName": target.name,
            ]
        )
    }

    private static func jsonPackageIdentity(_ object: [String: Any]) -> String {
        guard let packageRef = object["packageRef"] as? [String: Any],
              let identity = packageRef["identity"] as? String
        else {
            return ""
        }
        return identity
    }
}
