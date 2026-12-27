import Foundation

struct Cache: Sendable {
    let root: URL

    init(root: URL?) async throws {
        self.root = try Cache.resolvedRoot(root)
        let cacheRoot = self.root
        let topLevelPaths = [
            "sources",
            "archives",
            "registry",
            "metadata",
            "locks",
            "virtual",
            "artifacts",
        ]
        try await ConcurrentTasks.forEach(topLevelPaths) { path in
            try await fileSystem.makeDirectory(
                at: cacheRoot.appendingPathComponent(path).absolutePath,
                options: [.createTargetParentDirectories]
            )
        }
        try await ConcurrentTasks.forEach([
            "registry/archives",
            "metadata/remotes",
            "virtual/checkouts",
        ]) { path in
            try await fileSystem.makeDirectory(
                at: cacheRoot.appendingPathComponent(path).absolutePath
            )
        }
    }

    func sourcePath(pin: ResolvedPin) throws -> URL {
        try Cache.sourcePath(root: root, pin: pin)
    }

    static func sourcePath(root: URL, pin: ResolvedPin) throws -> URL {
        if pin.kind == "registry" {
            throw ToolError.message("registry source paths require registry URL and checksum")
        }
        let version = pin.state.version ?? pin.state.branch ?? "revision"
        return
            try root
                .appendingPathComponent("sources")
                .appendingPathComponent(SafePathComponent.make(pin.identity))
                .appendingPathComponent(
                    SafePathComponent.make("\(version)-\(pin.revision())"))
    }

    func archivePath(url: String, revision: String) -> URL {
        root
            .appendingPathComponent("archives")
            .appendingPathComponent(
                "\(Hashing.stable(SourceControlLocations.canonicalLocation(url)))-\(revision).tar.gz")
    }

    /// The path is keyed on what a `Package.resolved` pin already carries, so it can be probed
    /// without asking the registry anything. The archive checksum identifies the payload rather
    /// than the location, so it is recorded inside the directory
    /// (`WorkspaceRestorer.registryChecksumMarkerFilename`) instead of in the path.
    func registrySourcePath(
        identity: String,
        version: String,
        registryURL: String
    ) -> URL {
        Cache.registrySourcePath(
            root: root, identity: identity, version: version, registryURL: registryURL
        )
    }

    static func registrySourcePath(
        root: URL,
        identity: String,
        version: String,
        registryURL: String
    ) -> URL {
        root
            .appendingPathComponent("sources")
            .appendingPathComponent(SafePathComponent.make(identity))
            .appendingPathComponent(
                SafePathComponent.make([
                    version,
                    String(Hashing.stable(registryURL).prefix(12)),
                    "registry",
                ].joined(separator: "-"))
            )
    }

    func registryArchivePath(
        identity: String,
        version: String,
        registryURL: String,
        checksum: String
    ) -> URL {
        root
            .appendingPathComponent("registry/archives")
            .appendingPathComponent(
                SafePathComponent.make([
                    Hashing.stable(identity),
                    version,
                    String(Hashing.stable(registryURL).prefix(12)),
                    checksum,
                ].joined(separator: "-") + ".zip")
            )
    }

    func binaryArtifactArchivePath(url: String, checksum: String) -> URL {
        root
            .appendingPathComponent("archives")
            .appendingPathComponent(
                "artifact-\(Hashing.stable(url))-\(String(checksum.prefix(12))).zip")
    }

    func binaryArtifactDirectory(identity: String, targetName: String, checksum: String) -> URL {
        root
            .appendingPathComponent("artifacts")
            .appendingPathComponent(SafePathComponent.make(identity))
            .appendingPathComponent(
                SafePathComponent.make("\(targetName)-\(String(checksum.prefix(12)))"))
    }

    func remoteVersionsPath(location: String) -> URL {
        root
            .appendingPathComponent("metadata/remotes")
            .appendingPathComponent("\(Hashing.stable(location)).json")
    }

    /// Publishers take the lock exclusively. A restore that links an existing entry takes it
    /// shared, so `CachePruner` cannot evict the entry between the check and the link.
    func lock(namespace: String, key: String, shared: Bool = false) async throws -> PathLock {
        try await PathLock.acquire(at: lockPath(namespace: namespace, key: key), shared: shared)
    }

    static func lockPath(root: URL, namespace: String, key: String) -> URL {
        root.appendingPathComponent("locks").appendingPathComponent(namespace)
            .appendingPathComponent("\(Hashing.stable(key)).lock")
    }

    private func lockPath(namespace: String, key: String) -> URL {
        Cache.lockPath(root: root, namespace: namespace, key: key)
    }

    /// Runs `body` on `entry` under a shared lock when `isUsable` accepts it, after recording
    /// the use, and returns nil otherwise. Callers fall back to their exclusive publish path.
    func withEntryInUse<T>(
        namespace: String,
        _ entry: URL,
        isUsable: () async throws -> Bool,
        body: () async throws -> T
    ) async throws -> T? {
        let lock = try await lock(namespace: namespace, key: entry.path, shared: true)
        defer { withExtendedLifetime(lock) {} }
        guard try await isUsable() else { return nil }
        await Cache.markUsed(entry)
        return try await body()
    }

    /// Records that an entry was used, as its modification time. Entries are immutable and
    /// keyed by content, so the time is not part of any cache identity; `CachePruner` reads it
    /// as the entry's last use. Symlinks into the cache do not update access times.
    static func markUsed(_ entry: URL) async {
        guard let path = try? entry.absolutePath else { return }
        try? await fileSystem.setFileTimes(of: path, lastAccessDate: nil, lastModificationDate: Date())
    }

    func hasCachedSources() async throws -> Bool {
        try await Cache.hasCachedSources(at: root)
    }

    static func resolvedRoot(_ root: URL?) throws -> URL {
        try root ?? defaultRoot()
    }

    static func hasCachedSources(at root: URL) async throws -> Bool {
        let sources = root.appendingPathComponent("sources")
        guard try await fileSystem.exists(sources.absolutePath) else {
            return false
        }
        return try await !fileSystem.contentsOfDirectory(at: sources).isEmpty
    }

    private static func defaultRoot() throws -> URL {
        let env = Environment.normalized(ProcessInfo.processInfo.environment)
        if let xdg = env["XDG_CACHE_HOME"], xdg.isAbsoluteFilePath {
            return URL(fileURLWithPath: xdg).appendingPathComponent("swifterpm")
        }
        #if os(Windows)
            if let local = env["LOCALAPPDATA"], local.isAbsoluteFilePath {
                return URL(fileURLWithPath: local).appendingPathComponent("swifterpm")
            }
        #endif
        if let home = env["HOME"], home.isAbsoluteFilePath {
            return URL(fileURLWithPath: home).appendingPathComponent(".cache/swifterpm")
        }
        throw ToolError.message("could not find user cache directory from XDG_CACHE_HOME or HOME")
    }
}
