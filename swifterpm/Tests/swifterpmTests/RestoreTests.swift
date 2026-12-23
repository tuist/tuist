import Foundation
import Synchronization
import Testing
@testable import SwifterPMCore
#if canImport(TestCoverageAttribution)
    import TestCoverageAttribution
#endif

@Suite(.coverageAttribution)
struct RestoreTests {
    @Test
    func restorePackageWithNoPinsUsesScopedScratchAndCache() async throws {
        try await withTemporaryDirectory { root in
            let scratch = root.appendingPathComponent("scratch")
            let cache = try await Cache(root: root.appendingPathComponent("cache"))

            try await WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                resolved: ResolvedPins(originHash: nil, pins: [], version: 3),
                progress: nil
            )

            #expect(try await fileSystem.exists(scratch.appendingPathComponent("checkouts").absolutePath))
            #expect(
                try await fileSystem.exists(scratch.appendingPathComponent("registry/downloads").absolutePath))
        }
    }

    #if os(macOS)
        /// `swift package dump-package` and `resolve` run from the package's real directory, so SwiftPM records local
        /// packages under `/private/var` however the package directory is spelled, and normalizes paths syntactically
        /// (`AbsolutePath`), never dropping `/private`. Foundation's `standardizedFileURL` drops it whenever the shorter
        /// path exists, which recorded them under `/var` instead.
        @Test(
            .enabled(
                if: ["/var/", "/tmp/", "/private/var/", "/private/tmp/"].contains { NSTemporaryDirectory().hasPrefix($0) },
                "Temporary directories need a spelling with and without /private"
            ),
            arguments: [true, false]
        )
        func restoreRecordsLocalPackagesWhereSwiftPMDoes(underPrivate: Bool) async throws {
            try await withTemporaryDirectory { temporaryDirectory in
                let path = temporaryDirectory.path
                let realPath = path.hasPrefix("/private/") ? path : "/private\(path)"
                let root = URL(fileURLWithPath: underPrivate ? realPath : String(realPath.dropFirst("/private".count)))
                let package = root.appendingPathComponent("App")
                try await writeMinimalPackageManifest(at: root.appendingPathComponent("Local"), name: "Local")
                try await fileSystem.makeDirectory(at: package.absolutePath, options: [.createTargetParentDirectories])
                try await fileSystem.atomicWrite(
                    """
                    // swift-tools-version: 6.0
                    import PackageDescription
                    let package = Package(name: "App", dependencies: [.package(path: "../Local")])
                    """,
                    to: package.appendingPathComponent("Package.swift")
                )
                try await fileSystem.atomicWrite(
                    #"{"pins":[],"version":3}"#, to: package.appendingPathComponent("Package.resolved")
                )

                try await SwifterPM().restore(
                    SwifterPMRestoreRequest(
                        packageDirectory: package,
                        cacheDirectory: root.appendingPathComponent("cache"),
                        disableSandbox: true,
                        disablePackageInfoCache: true,
                        quiet: true
                    )
                )

                let data = try await fileSystem.readFile(
                    at: URL(fileURLWithPath: "\(package.path)/.build/workspace-state.json").absolutePath
                )
                let object = try #require(
                    (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["object"] as? [String: Any]
                )
                let locations = (object["dependencies"] as? [[String: Any]] ?? []).compactMap {
                    ($0["packageRef"] as? [String: Any])?["location"] as? String
                }
                #expect(locations == ["\(realPath)/Local"])
            }
        }
    #endif

    @Test
    func ensureSourceFallsBackWhenServerRejectsShallowFetch() async throws {
        try await withTemporaryDirectory { root in
            try await withLocalHTTPServer { server in
                let repo = root.appendingPathComponent("Dependency")
                try await writeMinimalPackageManifest(at: repo, name: "Dependency")
                let revision = try await initCommittedGitRepository(at: repo)
                try await serveGitRepositoryWithoutShallowSupport(repo, revision: revision, server: server)
                let location = server.url(path: "/Dependency.git").absoluteString
                let pin = ResolvedPin(
                    identity: "dependency",
                    kind: "remoteSourceControl",
                    location: location,
                    state: ResolvedState(branch: nil, revision: revision, version: nil)
                )
                let cache = try await Cache(root: root.appendingPathComponent("cache"))

                let source = try await WorkspaceRestorer.ensureSource(cache: cache, pin: pin, location: location)

                #expect(
                    try await fileSystem.readFile(at: source.appendingPathComponent("Package.swift").absolutePath)
                        == fileSystem.readFile(at: repo.appendingPathComponent("Package.swift").absolutePath)
                )
                #expect(
                    try await fileSystem.readTextFile(
                        at: source.appendingPathComponent(WorkspaceRestorer.sourceRevisionMarkerFilename).absolutePath
                    ) == revision
                )
                #expect(try await !fileSystem.exists(source.appendingPathComponent(".git").absolutePath))
                #expect(server.requestedPaths == [
                    "/Dependency.git/info/refs",
                    "/Dependency.git/info/refs",
                    "/Dependency.git/git-upload-pack",
                ])

                let cachedSource = try await WorkspaceRestorer.ensureSource(cache: cache, pin: pin, location: location)
                #expect(cachedSource.path == source.path)
                #expect(server.requestedPaths.count == 3)
            }
        }
    }

    @Test
    func ensureSourceReportsFullFetchFailureAfterShallowRejection() async throws {
        try await withTemporaryDirectory { root in
            try await withLocalHTTPServer { server in
                let repo = root.appendingPathComponent("Dependency")
                try await writeMinimalPackageManifest(at: repo, name: "Dependency")
                let revision = try await initCommittedGitRepository(at: repo)
                try await serveGitRepositoryWithoutShallowSupport(repo, revision: revision, server: server)
                server.respond(to: "/Dependency.git/git-upload-pack", with: [.status(503)])
                let location = server.url(path: "/Dependency.git").absoluteString
                let pin = ResolvedPin(
                    identity: "dependency",
                    kind: "remoteSourceControl",
                    location: location,
                    state: ResolvedState(branch: nil, revision: revision, version: nil)
                )
                let cache = try await Cache(root: root.appendingPathComponent("cache"))

                await #expect(throws: (any Error).self) {
                    do {
                        _ = try await WorkspaceRestorer.ensureSource(cache: cache, pin: pin, location: location)
                    } catch {
                        #expect(String(describing: error).contains(location))
                        #expect(String(describing: error).contains("503"))
                        throw error
                    }
                }
                #expect(try await !fileSystem.exists(cache.sourcePath(pin: pin).absolutePath))
                #expect(server.requestedPaths == [
                    "/Dependency.git/info/refs",
                    "/Dependency.git/info/refs",
                    "/Dependency.git/git-upload-pack",
                ])
            }
        }
    }

    @Test
    func ensureSourceRestoresPinnedSnapshotWhenShallowFetchIsSupported() async throws {
        try await withTemporaryDirectory { root in
            let repo = root.appendingPathComponent("Dependency")
            try await writeMinimalPackageManifest(at: repo, name: "Dependency")
            let revision = try await initCommittedGitRepository(at: repo)
            try await fileSystem.atomicWrite("newer content", to: repo.appendingPathComponent("new-file"))
            try await commitAll(in: repo, message: "newer commit")
            let pin = ResolvedPin(
                identity: "dependency",
                kind: "localSourceControl",
                location: repo.path,
                state: ResolvedState(branch: nil, revision: revision, version: nil)
            )
            let cache = try await Cache(root: root.appendingPathComponent("cache"))

            let source = try await WorkspaceRestorer.ensureSource(cache: cache, pin: pin, location: repo.path)

            let marker = try await fileSystem.readFile(
                at: source.appendingPathComponent(WorkspaceRestorer.sourceRevisionMarkerFilename).absolutePath
            )
            #expect(String(decoding: marker, as: UTF8.self) == revision)
            let expectedManifest = try await fileSystem.readFile(at: repo.appendingPathComponent("Package.swift").absolutePath)
            #expect(try await fileSystem
                .readFile(at: source.appendingPathComponent("Package.swift").absolutePath) == expectedManifest)
            #expect(try await !fileSystem.exists(source.appendingPathComponent(".git").absolutePath))
            #expect(try await !fileSystem.exists(source.appendingPathComponent("new-file").absolutePath))
        }
    }

    /// A `Package.resolved` comes from the repository being built, so a revision such as
    /// `--upload-pack=<command>` must never reach Git as an option.
    @Test
    func ensureSourceRejectsRevisionThatIsNotACommitHash() async throws {
        try await withTemporaryDirectory { root in
            let repo = root.appendingPathComponent("Dependency")
            try await writeMinimalPackageManifest(at: repo, name: "Dependency")
            _ = try await initCommittedGitRepository(at: repo)
            let proof = root.appendingPathComponent("upload-pack-ran")
            let pin = ResolvedPin(
                identity: "dependency",
                kind: "localSourceControl",
                location: repo.path,
                state: ResolvedState(branch: nil, revision: "--upload-pack=touch \(proof.path) #", version: "1.0.0")
            )
            let cache = try await Cache(root: root.appendingPathComponent("cache"))

            let error = await #expect(throws: ToolError.self) {
                try await WorkspaceRestorer.ensureSource(cache: cache, pin: pin, location: repo.path)
            }
            #expect(error?.description == "dependency has a source-control revision that is not a commit hash")
            #expect(try await !fileSystem.exists(proof.absolutePath))
        }
    }

    @Test(arguments: [401, 403, 404, 503])
    func ensureSourceDoesNotRetryUnrelatedFetchFailures(status: Int) async throws {
        try await withTemporaryDirectory { root in
            try await withLocalHTTPServer { server in
                server.respond(to: "/Dependency.git/info/refs", with: [.status(status)])
                let location = server.url(path: "/Dependency.git").absoluteString
                let pin = ResolvedPin(
                    identity: "dependency",
                    kind: "remoteSourceControl",
                    location: location,
                    state: ResolvedState(branch: nil, revision: String(repeating: "a", count: 40), version: nil)
                )
                let cache = try await Cache(root: root.appendingPathComponent("cache"))

                await #expect(throws: (any Error).self) {
                    try await WorkspaceRestorer.ensureSource(cache: cache, pin: pin, location: location)
                }
                #expect(server.requestedPaths == ["/Dependency.git/info/refs"])
            }
        }
    }

    /// A Git smart-HTTP advertisement without the `shallow` capability makes real Git reject
    /// --depth before sending a pack request. A non-shallow fetch can consume the same pack.
    private func serveGitRepositoryWithoutShallowSupport(
        _ repo: URL, revision: String, server: LocalHTTPServer
    ) async throws {
        func packet(_ payload: String) -> String {
            String(format: "%04x", payload.utf8.count + 4) + payload
        }
        let advertisement = packet("# service=git-upload-pack\n") + "0000"
            + packet("\(revision) HEAD\0multi_ack_detailed\n") + "0000"
        server.respond(to: "/Dependency.git/info/refs", with: [
            .init(
                statusCode: 200,
                headers: ["Content-Type": "application/x-git-upload-pack-advertisement"],
                body: advertisement
            ),
        ])
        let pack = try await SystemProcess.run(
            "/usr/bin/git", ["pack-objects", "--all", "--stdout"], workingDirectory: repo
        ).stdout
        var response = Data("0008NAK\n".utf8)
        response.append(pack)
        server.respond(to: "/Dependency.git/git-upload-pack", with: [
            .init(
                statusCode: 200,
                headers: ["Content-Type": "application/x-git-upload-pack-result"],
                data: response
            ),
        ])
    }

    @Test
    func restorePackageDoesNotInitializeGitSubmodules() async throws {
        try await withTemporaryDirectory { root in
            let repo = root.appendingPathComponent("BrokenSubmodule")
            let scratch = root.appendingPathComponent("scratch")
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let revision = try await writeGitPackageWithBrokenSubmodule(at: repo)
            let pin = ResolvedPin(
                identity: "broken-submodule",
                kind: "localSourceControl",
                location: repo.path,
                state: ResolvedState(branch: nil, revision: revision, version: nil)
            )
            let resolved = ResolvedPins(originHash: "origin", pins: [pin], version: 3)

            try await WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                resolved: resolved,
                progress: nil,
                disableSandbox: true
            )

            let checkout = scratch.appendingPathComponent("checkouts/BrokenSubmodule")
            #expect(try await fileSystem.exists(checkout.appendingPathComponent("DevOnly").absolutePath))
            #expect(fileSystem.existsIncludingSymlinks(checkout.appendingPathComponent(".ruby_version")))
        }
    }

    @Test
    func restorePackageInitializesRequiredGitSubmodules() async throws {
        try await withTemporaryDirectory { root in
            let repo = root.appendingPathComponent("libwebp-Xcode")
            let submodule = root.appendingPathComponent("libwebp")
            let scratch = root.appendingPathComponent("scratch")
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let revision = try await writeGitPackageWithRequiredSubmodule(
                packageRepo: repo,
                submoduleRepo: submodule
            )
            let pin = ResolvedPin(
                identity: "libwebp-xcode",
                kind: "localSourceControl",
                location: repo.path,
                state: ResolvedState(branch: nil, revision: revision, version: nil)
            )
            let resolved = ResolvedPins(originHash: "origin", pins: [pin], version: 3)

            try await WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                resolved: resolved,
                progress: nil,
                disableSandbox: true
            )

            let checkout = scratch.appendingPathComponent("checkouts/libwebp-Xcode")
            #expect(
                try await fileSystem.exists(
                    checkout.appendingPathComponent("libwebp/src/decode.c").absolutePath
                ))
            #expect(
                try await fileSystem.exists(
                    checkout.appendingPathComponent("libwebp/sharpyuv/sharpyuv.c").absolutePath
                ))
        }
    }

    /// Once a checkout populates the cache, the marker written next to Package.swift is what
    /// future resolves compare `pin.revision()` against. If the marker is missing or points to
    /// a different SHA the cache entry is treated as unusable and re-fetched, which is the
    /// second half of the fix for the 12-char cache-key collision.
    @Test
    func restorePackageWritesSourceRevisionMarkerIntoTheCachedSourceDirectory() async throws {
        try await withTemporaryDirectory { root in
            let repo = root.appendingPathComponent("libwebp-Xcode")
            let submodule = root.appendingPathComponent("libwebp")
            let scratch = root.appendingPathComponent("scratch")
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let revision = try await writeGitPackageWithRequiredSubmodule(
                packageRepo: repo,
                submoduleRepo: submodule
            )
            let pin = ResolvedPin(
                identity: "libwebp-xcode",
                kind: "localSourceControl",
                location: repo.path,
                state: ResolvedState(branch: nil, revision: revision, version: nil)
            )
            let resolved = ResolvedPins(originHash: "origin", pins: [pin], version: 3)

            try await WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                resolved: resolved,
                progress: nil,
                disableSandbox: true
            )

            let markerPath = try cache.sourcePath(pin: pin)
                .appendingPathComponent(WorkspaceRestorer.sourceRevisionMarkerFilename)
            #expect(try await fileSystem.exists(markerPath.absolutePath))
            let markerData = try await fileSystem.readFile(at: markerPath.absolutePath)
            let recorded = String(decoding: markerData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(recorded == revision)
        }
    }

    @Test
    func restorePackageRefreshesCachedSourceWhenSubmodulesAreMissing() async throws {
        try await withTemporaryDirectory { root in
            let repo = root.appendingPathComponent("libwebp-Xcode")
            let submodule = root.appendingPathComponent("libwebp")
            let scratch = root.appendingPathComponent("scratch")
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let revision = try await writeGitPackageWithRequiredSubmodule(
                packageRepo: repo,
                submoduleRepo: submodule
            )
            let pin = ResolvedPin(
                identity: "libwebp-xcode",
                kind: "localSourceControl",
                location: repo.path,
                state: ResolvedState(branch: nil, revision: revision, version: nil)
            )
            let cachedSource = try cache.sourcePath(pin: pin)
            try await fileSystem.makeDirectory(
                at: cachedSource.absolutePath,
                options: [.createTargetParentDirectories]
            )
            try await fileSystem.write(
                await fileSystem.readFile(
                    at: repo.appendingPathComponent("Package.swift").absolutePath
                ),
                to: cachedSource.appendingPathComponent("Package.swift")
            )
            try await fileSystem.write(
                await fileSystem.readFile(
                    at: repo.appendingPathComponent(".gitmodules").absolutePath
                ),
                to: cachedSource.appendingPathComponent(".gitmodules")
            )
            let resolved = ResolvedPins(originHash: "origin", pins: [pin], version: 3)

            try await WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                resolved: resolved,
                progress: nil,
                disableSandbox: true
            )

            let checkout = scratch.appendingPathComponent("checkouts/libwebp-Xcode")
            #expect(
                try await fileSystem.exists(
                    checkout.appendingPathComponent("libwebp/src/decode.c").absolutePath
                ))
        }
    }

    @Test
    func writeWorkspaceStateWritesSourceControlAndRegistryDependencies() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            try await writeCachedManifest(emptyManifest(), packageDir: package)

            let resolved = ResolvedPins(
                originHash: "origin",
                pins: [
                    ResolvedPin(
                        identity: "foo",
                        kind: "remoteSourceControl",
                        location: "https://github.com/example/foo.git",
                        state: ResolvedState(
                            branch: nil, revision: "abcdef1234567890", version: "1.2.3"
                        )
                    ),
                    ResolvedPin(
                        identity: "example.package",
                        kind: "registry",
                        location: "",
                        state: ResolvedState(branch: nil, revision: nil, version: "2.3.4")
                    ),
                ],
                version: 3
            )

            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package, scratchDir: scratch, mirrors: MirrorConfig(), resolved: resolved, disableSandbox: false
            )

            let statePath = scratch.appendingPathComponent("workspace-state.json")
            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: statePath.absolutePath))
                    as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let dependencies = try #require(object["dependencies"] as? [[String: Any]])
            #expect(dependencies.count == 2)
            #expect(
                Set(
                    dependencies.compactMap {
                        ($0["packageRef"] as? [String: Any])?["identity"] as? String
                    })
                    == ["foo", "example.package"])
        }
    }

    @Test
    func writeWorkspaceStateRecordsRegistryOriginalLocationAsSCMURL() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            try await writeCachedManifest(emptyManifest(), packageDir: package)

            let resolved = ResolvedPins(
                originHash: "origin",
                pins: [
                    ResolvedPin(
                        identity: "apple.swift-log",
                        kind: "registry",
                        location: "",
                        state: ResolvedState(branch: nil, revision: nil, version: "1.6.1"),
                        originalLocation: "https://github.com/apple/swift-log.git"
                    ),
                    ResolvedPin(
                        identity: "example.package",
                        kind: "registry",
                        location: "",
                        state: ResolvedState(branch: nil, revision: nil, version: "2.3.4")
                    ),
                ],
                version: 3
            )

            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package, scratchDir: scratch, mirrors: MirrorConfig(), resolved: resolved, disableSandbox: false
            )

            let statePath = scratch.appendingPathComponent("workspace-state.json")
            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: statePath.absolutePath))
                    as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let dependencies = try #require(object["dependencies"] as? [[String: Any]])
            let states = Dictionary(
                uniqueKeysWithValues: try dependencies.map { dependency in
                    let identity = try #require(
                        (dependency["packageRef"] as? [String: Any])?["identity"] as? String
                    )
                    return (identity, try #require(dependency["state"] as? [String: Any]))
                }
            )
            let swiftLog = try #require(states["apple.swift-log"])
            #expect(swiftLog["name"] as? String == "registryDownload")
            #expect(swiftLog["scmUrl"] as? String == "https://github.com/apple/swift-log.git")
            let examplePackage = try #require(states["example.package"])
            #expect(examplePackage["name"] as? String == "registryDownload")
            #expect(examplePackage["scmUrl"] == nil)
        }
    }

    @Test
    func writeWorkspaceStatePreservesAndSanitizesExistingPrebuilts() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let statePath = scratch.appendingPathComponent("workspace-state.json")
            let prebuiltPath = "\(scratch.path)/prebuilts/swift-syntax/601.0.0/swiftlang-6.2.0.19.9-macosx26.0-SwiftSyntax"
            try await writeCachedManifest(emptyManifest(), packageDir: package)
            try await writeCachedManifest(
                emptyManifest(name: "SwiftSyntax"), packageDir: scratch.appendingPathComponent("checkouts/swift-syntax")
            )
            try await fileSystem.makeDirectory(
                at: URL(fileURLWithPath: prebuiltPath).absolutePath, options: [.createTargetParentDirectories]
            )
            try await fileSystem.atomicWrite(
                JSONFormatter.prettyData([
                    "object": [
                        "artifacts": [],
                        "dependencies": [],
                        "prebuilts": [
                            [
                                "identity": "swift-syntax",
                                "version": "601.0.0",
                                "libraryName": "SwiftSyntax",
                                "path": "\(prebuiltPath)\u{0}",
                                "checkoutPath": "\(scratch.path)/checkouts/swift-syntax\u{0}",
                                "products": ["SwiftSyntax"],
                                "includePath": ["Sources/_SwiftSyntaxCShims/include\u{0}"],
                                "cModules": ["_SwiftSyntaxCShims"],
                            ],
                        ],
                    ],
                    "version": 7,
                ]),
                to: statePath
            )

            try await rewriteWorkspaceState(
                prebuiltName: "swiftlang-6.2.0.19.9-macosx26.0",
                package: package,
                scratch: scratch,
                pins: [swiftSyntaxPin(version: "601.0.0")]
            )

            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: statePath.absolutePath))
                    as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let prebuilts = try #require(object["prebuilts"] as? [[String: Any]])
            let prebuilt = try #require(prebuilts.first)

            #expect(prebuilts.count == 1)
            #expect(prebuilt["identity"] as? String == "swift-syntax")
            #expect(prebuilt["libraryName"] as? String == "SwiftSyntax")
            #expect(prebuilt["path"] as? String == prebuiltPath)
            #expect(prebuilt["checkoutPath"] as? String == "\(scratch.path)/checkouts/swift-syntax")
            #expect(
                prebuilt["includePath"] as? [String] == [
                    "Sources/_SwiftSyntaxCShims/include",
                ])
        }
    }

    enum StalePrebuilt: CaseIterable {
        case anotherCompiler
        case anotherSDK
        case anotherVersion
        case missingDirectory
        case incompleteEntry
    }

    @Test(arguments: StalePrebuilt.allCases)
    func writeWorkspaceStateDropsPrebuiltsSwiftPMWouldNotProduceAndWarns(_ stale: StalePrebuilt) async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            try await writeCachedManifest(emptyManifest(), packageDir: package)
            try await writeCachedManifest(
                emptyManifest(name: "SwiftSyntax"), packageDir: scratch.appendingPathComponent("checkouts/swift-syntax")
            )
            let current = "swiftlang-6.3.1.2.3-macosx26.0"
            var recorded = switch stale {
            case .anotherCompiler:
                swiftSyntaxPrebuilt(scratchDir: scratch, version: "603.0.0", name: "swiftlang-6.3.0.1.1-macosx26.0")
            case .anotherSDK:
                swiftSyntaxPrebuilt(scratchDir: scratch, version: "603.0.0", name: "swiftlang-6.3.1.2.3-macosx27.0")
            case .anotherVersion:
                swiftSyntaxPrebuilt(scratchDir: scratch, version: "602.0.0", name: current)
            case .missingDirectory, .incompleteEntry:
                swiftSyntaxPrebuilt(scratchDir: scratch, version: "603.0.0", name: current)
            }
            if stale == .incompleteEntry {
                recorded["version"] = nil
            }
            try await writeWorkspaceState(prebuilts: [recorded], scratchDir: scratch)
            if stale == .missingDirectory {
                try await fileSystem.removePath(scratch.appendingPathComponent("prebuilts"))
            }
            let warnings = Recorded([String]())

            try await Environment.$warningHandler.withValue({ message in warnings.value.withLock { $0.append(message) } }) {
                try await rewriteWorkspaceState(
                    prebuiltName: current, package: package, scratch: scratch, pins: [swiftSyntaxPin(version: "603.0.0")]
                )
            }

            #expect(try await recordedPrebuiltPaths(scratchDir: scratch).isEmpty)
            let warning = try #require(warnings.value.withLock { $0.count == 1 ? $0.first : nil })
            #expect(warning.contains("swift-syntax"))
        }
    }

    @Test
    func writeWorkspaceStateRebasesPrebuiltsRecordedInAMovedScratchDirectory() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            try await writeCachedManifest(emptyManifest(), packageDir: package)
            try await writeCachedManifest(
                emptyManifest(name: "SwiftSyntax"), packageDir: scratch.appendingPathComponent("checkouts/swift-syntax")
            )
            let current = "swiftlang-6.3.1.2.3-macosx26.0"
            try await writeWorkspaceState(
                prebuilts: [swiftSyntaxPrebuilt(scratchDir: root.appendingPathComponent("moved"), version: "603.0.0", name: current)],
                scratchDir: scratch
            )
            let extracted = swiftSyntaxPrebuilt(scratchDir: scratch, version: "603.0.0", name: current)
            try await fileSystem.makeDirectory(
                at: URL(fileURLWithPath: try #require(extracted["path"] as? String)).absolutePath,
                options: [.createTargetParentDirectories]
            )

            try await rewriteWorkspaceState(
                prebuiltName: current, package: package, scratch: scratch, pins: [swiftSyntaxPin(version: "603.0.0")]
            )

            let data = try await fileSystem.readFile(at: scratch.appendingPathComponent("workspace-state.json").absolutePath)
            let state = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let prebuilt = try #require((object["prebuilts"] as? [[String: Any]])?.first)
            #expect(prebuilt["path"] as? String == extracted["path"] as? String)
            #expect(prebuilt["checkoutPath"] as? String == extracted["checkoutPath"] as? String)
        }
    }

    @Test
    func writeWorkspaceStateKeepsPrebuiltsUncheckedAgainstAnUnknownToolchainAndWarns() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            try await writeCachedManifest(emptyManifest(), packageDir: package)
            try await writeCachedManifest(
                emptyManifest(name: "SwiftSyntax"), packageDir: scratch.appendingPathComponent("checkouts/swift-syntax")
            )
            let pinned = swiftSyntaxPrebuilt(scratchDir: scratch, version: "603.0.0", name: "swiftlang-6.3.0.1.1-macosx26.0")
            try await writeWorkspaceState(
                prebuilts: [
                    swiftSyntaxPrebuilt(scratchDir: scratch, version: "602.0.0", name: "swiftlang-6.3.0.1.1-macosx26.0"),
                    pinned,
                ],
                scratchDir: scratch
            )
            let warnings = Recorded([String]())

            try await Environment.$warningHandler.withValue({ message in warnings.value.withLock { $0.append(message) } }) {
                try await rewriteWorkspaceState(
                    prebuiltName: nil, package: package, scratch: scratch, pins: [swiftSyntaxPin(version: "603.0.0")]
                )
            }

            #expect(try await recordedPrebuiltPaths(scratchDir: scratch) == [pinned["path"] as? String])
            let recordedWarnings = warnings.value.withLock { $0 }
            #expect(recordedWarnings.count == 2)
            #expect(recordedWarnings.contains { $0.contains("could not determine which prebuilts") })
            #expect(recordedWarnings.contains { $0.contains("swift-syntax 602.0.0 MacroSupport") })
        }
    }

    @Test
    func writeWorkspaceStateDoesNotProbeTheToolchainWithoutPrebuilts() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            try await writeCachedManifest(emptyManifest(), packageDir: package)
            try await writeWorkspaceState(prebuilts: [], scratchDir: scratch)
            let probes = Recorded(0)

            try await WorkspacePrebuilts.$nameProbe.withValue({ _ in
                probes.value.withLock { $0 += 1 }
                return "swiftlang-6.3.1.2.3-macosx26.0"
            }) {
                try await WorkspaceRestorer.writeWorkspaceState(
                    packageDir: package,
                    scratchDir: scratch,
                    mirrors: MirrorConfig(),
                    resolved: ResolvedPins(originHash: "origin", pins: [], version: 3),
                    disableSandbox: false
                )
            }

            #expect(probes.value.withLock { $0 } == 0)
        }
    }

    @Test
    func compilerTagMatchesTheNameSwiftPMGivesPrebuilts() {
        #expect(
            WorkspacePrebuilts.compilerTag(targetInfo: [
                "swiftCompilerTag": "swiftlang-6.4.2.1.4",
                "compilerVersion": "Apple Swift version 6.4.2 (swiftlang-6.4.2.1.3 clang-2100.4.1.1)",
            ]) == "swiftlang-6.4.2.1.4"
        )
        #expect(
            WorkspacePrebuilts.compilerTag(targetInfo: [
                "compilerVersion": "Apple Swift version 6.1 (swiftlang-6.1.0.110.21 clang-1700.0.13.3)",
            ]) == "swiftlang-6.1.0.110.21"
        )
        #expect(
            WorkspacePrebuilts.compilerTag(targetInfo: [
                "compilerVersion": "Swift version 6.1.2 (swift-6.1.2-RELEASE)",
            ]) == "swift-6.1.2-RELEASE"
        )
        #expect(
            WorkspacePrebuilts.compilerTag(targetInfo: [
                "compilerVersion": "Swift version 6.3-dev (LLVM 1a2b3c, Swift 4d5e6f)",
            ]) == "swift-4d5e6f"
        )
    }

    @Test
    func linuxPlatformNameMatchesSwiftPM() {
        #expect(
            WorkspacePrebuilts.linuxPlatformName(
                osRelease: "ID=ubuntu\nVERSION_ID=\"24.04\"\nVERSION_CODENAME=noble\n", arch: "x86_64"
            ) == "ubuntu_noble_x86_64"
        )
        #expect(
            WorkspacePrebuilts.linuxPlatformName(osRelease: "ID=\"rhel\"\nVERSION_ID=\"9.4\"\n", arch: "aarch64")
                == "rhel_ubi9_aarch64"
        )
        #expect(
            WorkspacePrebuilts.linuxPlatformName(osRelease: "ID=fedora\nVERSION_ID=41\n", arch: "x86_64")
                == "fedora_39_x86_64"
        )
        #expect(WorkspacePrebuilts.linuxPlatformName(osRelease: "ID=arch\n", arch: "x86_64") == nil)
    }

    enum PrebuiltBeforeRestore: CaseIterable {
        case nothingRecorded
        case recordedForAnotherCompiler
    }

    @Test(arguments: PrebuiltBeforeRestore.allCases)
    func writeWorkspaceStateRestoresPrebuiltsFromTheCache(_ before: PrebuiltBeforeRestore) async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let cache = root.appendingPathComponent("cache")
            let current = "swiftlang-6.3.1.2.3-macosx26.0"
            try await writeCachedManifest(emptyManifest(), packageDir: package)
            try await writeCachedManifest(
                emptyManifest(name: "SwiftSyntax"), packageDir: scratch.appendingPathComponent("checkouts/swift-syntax")
            )
            if before == .recordedForAnotherCompiler {
                try await writeWorkspaceState(
                    prebuilts: [
                        swiftSyntaxPrebuilt(scratchDir: scratch, version: "603.0.0", name: "swiftlang-6.3.0.1.1-macosx26.0"),
                    ],
                    scratchDir: scratch
                )
            }
            try await writeCachedSwiftSyntaxPrebuilt(cacheDir: cache, version: "603.0.0", name: current)

            let warnings = Recorded([String]())

            try await Environment.$warningHandler.withValue({ message in warnings.value.withLock { $0.append(message) } }) {
                try await rewriteWorkspaceState(
                    prebuiltName: current, package: package, scratch: scratch, pins: [swiftSyntaxPin(version: "603.0.0")],
                    cache: cache
                )
            }

            let artifact = scratch.appendingPathComponent("prebuilts/swift-syntax/603.0.0/\(current)-MacroSupport")
            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: scratch.appendingPathComponent("workspace-state.json").absolutePath)
                ) as? [String: Any]
            )
            let prebuilts = try #require((state["object"] as? [String: Any])?["prebuilts"] as? [[String: Any]])
            #expect(prebuilts.count == 1)
            #expect(prebuilts.first?["path"] as? String == artifact.path)
            #expect(prebuilts.first?["version"] as? String == "603.0.0")
            #expect(prebuilts.first?["libraryName"] as? String == "MacroSupport")
            #expect(prebuilts.first?["products"] as? [String] == ["SwiftSyntax", "SwiftSyntaxMacros"])
            #expect(prebuilts.first?["includePath"] as? [String] == ["Sources/_SwiftSyntaxCShims/include"])
            #expect(
                prebuilts.first?["checkoutPath"] as? String
                    == scratch.appendingPathComponent("checkouts/swift-syntax").path
            )
            #expect(
                try await fileSystem.exists(
                    artifact.appendingPathComponent("Modules/SwiftSyntax.swiftmodule").absolutePath
                )
            )
            // The cache replaced the dropped entry, so nothing builds from source.
            #expect(warnings.value.withLock { $0 }.isEmpty)
        }
    }

    @Test
    func writeWorkspaceStateReusesAnExtractedPrebuiltLikeSwiftPM() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let cache = root.appendingPathComponent("cache")
            let current = "swiftlang-6.3.1.2.3-macosx26.0"
            try await writeCachedManifest(emptyManifest(), packageDir: package)
            try await writeCachedManifest(
                emptyManifest(name: "SwiftSyntax"), packageDir: scratch.appendingPathComponent("checkouts/swift-syntax")
            )
            try await writeCachedSwiftSyntaxPrebuilt(
                cacheDir: cache, version: "603.0.0", name: current, checksum: String(repeating: "0", count: 64)
            )
            let extracted = scratch.appendingPathComponent("prebuilts/swift-syntax/603.0.0/\(current)-MacroSupport")
            try await fileSystem.makeDirectory(at: extracted.absolutePath, options: [.createTargetParentDirectories])
            try await fileSystem.atomicWrite("extracted\n", to: extracted.appendingPathComponent("marker"))

            try await rewriteWorkspaceState(
                prebuiltName: current, package: package, scratch: scratch, pins: [swiftSyntaxPin(version: "603.0.0")],
                cache: cache
            )

            #expect(try await recordedPrebuiltPaths(scratchDir: scratch) == [extracted.path])
            #expect(try await fileSystem.exists(extracted.appendingPathComponent("marker").absolutePath))
        }
    }

    enum UnrestorableCachedPrebuilt: CaseIterable {
        case packageFromAnotherLocation
        case mirroredPackage
        case prebuiltsDisabled
        case checksumMismatch
    }

    @Test(arguments: UnrestorableCachedPrebuilt.allCases)
    func writeWorkspaceStateLeavesPrebuiltsThatSwiftPMWouldNotUseInTheCache(
        _ reason: UnrestorableCachedPrebuilt
    ) async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let cache = root.appendingPathComponent("cache")
            let current = "swiftlang-6.3.1.2.3-macosx26.0"
            try await writeCachedManifest(emptyManifest(), packageDir: package)
            try await writeCachedManifest(
                emptyManifest(name: "SwiftSyntax"), packageDir: scratch.appendingPathComponent("checkouts/swift-syntax")
            )
            try await writeCachedSwiftSyntaxPrebuilt(
                cacheDir: cache,
                version: "603.0.0",
                name: current,
                checksum: reason == .checksumMismatch ? String(repeating: "0", count: 64) : nil
            )
            var pin = swiftSyntaxPin(version: "603.0.0")
            var mirrors = MirrorConfig()
            switch reason {
            case .packageFromAnotherLocation:
                pin.location = "https://github.com/example/swift-syntax.git"
            case .mirroredPackage:
                mirrors = MirrorConfig([pin.location: "https://mirror.example.com/swift-syntax.git"])
            case .prebuiltsDisabled:
                try await fileSystem.atomicWrite("", to: cache.appendingPathComponent("prebuilts/noprebuilts"))
            case .checksumMismatch:
                break
            }

            try await rewriteWorkspaceState(
                prebuiltName: current, package: package, scratch: scratch, pins: [pin], cache: cache, mirrors: mirrors
            )

            let artifact = scratch.appendingPathComponent("prebuilts/swift-syntax/603.0.0/\(current)-MacroSupport")
            #expect(try await recordedPrebuiltPaths(scratchDir: scratch).isEmpty)
            #expect(try await !fileSystem.exists(artifact.absolutePath))
        }
    }

    @Test
    func writeWorkspaceStateDoesNotProbeTheToolchainWithoutCachedPrebuilts() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let cache = root.appendingPathComponent("cache")
            try await writeCachedManifest(emptyManifest(), packageDir: package)
            try await writeCachedManifest(
                emptyManifest(name: "SwiftSyntax"), packageDir: scratch.appendingPathComponent("checkouts/swift-syntax")
            )
            try await fileSystem.makeDirectory(
                at: cache.appendingPathComponent("prebuilts/swift-syntax/603.0.0").absolutePath,
                options: [.createTargetParentDirectories]
            )
            let probes = Recorded(0)

            try await WorkspacePrebuilts.$nameProbe.withValue({ _ in
                probes.value.withLock { $0 += 1 }
                return "swiftlang-6.3.1.2.3-macosx26.0"
            }) {
                try await WorkspaceRestorer.writeWorkspaceState(
                    packageDir: package,
                    scratchDir: scratch,
                    mirrors: MirrorConfig(),
                    resolved: ResolvedPins(originHash: "origin", pins: [swiftSyntaxPin(version: "603.0.0")], version: 3),
                    disableSandbox: false,
                    sourceCacheDirectory: cache
                )
            }

            #expect(probes.value.withLock { $0 } == 0)
        }
    }

    private final class Recorded<Value: Sendable>: Sendable {
        let value: Mutex<Value>

        init(_ value: Value) {
            self.value = Mutex(value)
        }
    }

    private func rewriteWorkspaceState(
        prebuiltName: String?,
        package: URL,
        scratch: URL,
        pins: [ResolvedPin],
        cache: URL? = nil,
        mirrors: MirrorConfig = MirrorConfig()
    ) async throws {
        try await WorkspacePrebuilts.$nameProbe.withValue({ _ in prebuiltName }) {
            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package,
                scratchDir: scratch,
                mirrors: mirrors,
                resolved: ResolvedPins(originHash: "origin", pins: pins, version: 3),
                disableSandbox: false,
                sourceCacheDirectory: cache
            )
        }
    }

    @Test
    func writeWorkspaceStateUsesSourceControlManifestNameAndCheckoutSubpath() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let checkout = scratch.appendingPathComponent("checkouts/deck-of-playing-cards")
            try await writeCachedManifest(emptyManifest(), packageDir: package)
            try await writeCachedManifest(
                emptyManifest(name: "DeckOfPlayingCards"),
                packageDir: checkout
            )

            let resolved = ResolvedPins(
                originHash: "origin",
                pins: [
                    ResolvedPin(
                        identity: "deck-of-playing-cards",
                        kind: "localSourceControl",
                        location: root.appendingPathComponent("deck-of-playing-cards").path,
                        state: ResolvedState(
                            branch: nil,
                            revision: "abcdef1234567890",
                            version: "1.0.0"
                        )
                    ),
                ],
                version: 3
            )

            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package,
                scratchDir: scratch,
                mirrors: MirrorConfig(),
                resolved: resolved,
                disableSandbox: false
            )

            let statePath = scratch.appendingPathComponent("workspace-state.json")
            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: statePath.absolutePath))
                    as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let dependencies = try #require(object["dependencies"] as? [[String: Any]])
            let dependency = try #require(dependencies.first)
            let packageRef = try #require(dependency["packageRef"] as? [String: Any])

            #expect(packageRef["name"] as? String == "DeckOfPlayingCards")
            #expect(dependency["subpath"] as? String == "deck-of-playing-cards")
        }
    }

    @Test
    func writeWorkspaceStateIncludesTransitiveFileSystemDependencies() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let localOne = package.appendingPathComponent("LocalOne")
            let localTwo = package.appendingPathComponent("LocalTwo")
            let scratch = root.appendingPathComponent("scratch")
            var rootManifest = emptyManifest()
            rootManifest["dependencies"] = [
                [
                    "fileSystem": [
                        [
                            "identity": "local-one",
                            "path": "LocalOne",
                        ],
                    ],
                ],
            ]
            var localOneManifest = emptyManifest(name: "LocalOne")
            localOneManifest["dependencies"] = [
                [
                    "fileSystem": [
                        [
                            "identity": "local-two",
                            "path": "../LocalTwo",
                        ],
                    ],
                ],
            ]

            try await writeCachedManifest(rootManifest, packageDir: package)
            try await writeCachedManifest(
                localOneManifest, packageDir: localOne,
                cacheFile: ManifestLoader.localCacheFilePath(rootPackageDir: package, packageDir: localOne)
            )
            // `../LocalTwo` resolves against LocalOne's real directory, as SwiftPM does, so under a `/var` temporary
            // directory SwifterPM looks LocalTwo's manifest up at its `/private/var` spelling.
            let resolvedLocalTwo = PathCanonicalizer.realpath(package).appendingPathComponent("LocalTwo")
            try await writeCachedManifest(
                emptyManifest(name: "LocalTwo"), packageDir: resolvedLocalTwo,
                cacheFile: ManifestLoader.localCacheFilePath(rootPackageDir: package, packageDir: resolvedLocalTwo)
            )

            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package,
                scratchDir: scratch,
                mirrors: MirrorConfig(),
                resolved: ResolvedPins(originHash: "origin", pins: [], version: 3),
                disableSandbox: false
            )

            let statePath = scratch.appendingPathComponent("workspace-state.json")
            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: statePath.absolutePath))
                    as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let dependencies = try #require(object["dependencies"] as? [[String: Any]])
            let refs = dependencies.compactMap { $0["packageRef"] as? [String: Any] }
            let refsByIdentity = Dictionary(
                uniqueKeysWithValues: refs.compactMap { ref -> (String, [String: Any])? in
                    guard let identity = ref["identity"] as? String else { return nil }
                    return (identity, ref)
                }
            )

            #expect(Set(refsByIdentity.keys) == ["local-one", "local-two"])
            // SwiftPM writes a fileSystem dependency's `location` and `state.path` as the path
            // the manifest declared, even when a link on the way in points somewhere else, so
            // a workspace state that recorded the resolved directory described the same
            // dependency by a directory SwiftPM never names.
            // `../LocalTwo` resolves against LocalOne's real directory, where SwiftPM dumps LocalOne, so it is spelled
            // `/private/var` under a `/var` temporary directory, as `swift package resolve` records it.
            let expectedLocalOne = localOne.path
            let expectedLocalTwo = PathCanonicalizer.realpath(localTwo).path
            #expect(refsByIdentity["local-one"]?["location"] as? String == expectedLocalOne)
            #expect(refsByIdentity["local-two"]?["location"] as? String == expectedLocalTwo)
            #expect(
                Set(dependencies.compactMap { ($0["state"] as? [String: Any])?["path"] as? String })
                    == [expectedLocalOne, expectedLocalTwo])
        }
    }

    @Test
    func writeWorkspaceStateWritesRootLocalBinaryArtifacts() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let framework = package.appendingPathComponent("XCFrameworks/Foo.xcframework")
            try await fileSystem.makeDirectory(at: framework.absolutePath, options: [.createTargetParentDirectories])
            try await fileSystem.atomicWrite(
                validXCFrameworkInfoPlist(),
                to: framework.appendingPathComponent("Info.plist")
            )
            try await writeCachedManifest(
                localBinaryTargetManifest(name: "Foo", path: "XCFrameworks/Foo.xcframework"),
                packageDir: package
            )

            let resolved = ResolvedPins(originHash: "origin", pins: [], version: 3)

            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package, scratchDir: scratch, mirrors: MirrorConfig(), resolved: resolved, disableSandbox: false
            )

            let statePath = scratch.appendingPathComponent("workspace-state.json")
            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: statePath.absolutePath))
                    as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let artifacts = try #require(object["artifacts"] as? [[String: Any]])
            let artifact = try #require(artifacts.first)
            let packageRef = try #require(artifact["packageRef"] as? [String: Any])
            let source = try #require(artifact["source"] as? [String: Any])
            #expect(artifacts.count == 1)
            #expect(artifact["targetName"] as? String == "Foo")
            #expect(artifact["path"] as? String == PathCanonicalizer.realpath(framework).path)
            #expect(packageRef["kind"] as? String == "root")
            #expect(packageRef["identity"] as? String == "package")
            #expect(source["type"] as? String == "local")
        }
    }

    @Test
    func writeWorkspaceStateRecordsLocalArtifactBundleTypes() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            try await makeExecutableArtifactBundle(
                at: package.appendingPathComponent("Binaries/Foo.artifactbundle"),
                targetName: "Foo"
            )
            try await writeCachedManifest(
                localBinaryTargetManifest(name: "Foo", path: "Binaries/Foo.artifactbundle"),
                packageDir: package
            )

            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package,
                scratchDir: scratch,
                mirrors: MirrorConfig(),
                resolved: ResolvedPins(originHash: "origin", pins: [], version: 3),
                disableSandbox: false
            )

            let statePath = scratch.appendingPathComponent("workspace-state.json")
            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: statePath.absolutePath))
                    as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let artifacts = try #require(object["artifacts"] as? [[String: Any]])
            let artifact = try #require(artifacts.first)
            let kind = try #require(artifact["kind"] as? [String: Any])
            let typedArchive = try #require(kind["typedArtifactsArchive"] as? [String: Any])

            #expect(artifacts.count == 1)
            #expect(typedArchive["_0"] as? [String] == ["executable"])
        }
    }

    @Test
    func writeWorkspaceStateWritesSymlinkedRegistryBinaryArtifacts() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let pin = ResolvedPin(
                identity: "example.package",
                kind: "registry",
                location: "",
                state: ResolvedState(branch: nil, revision: nil, version: "2.3.4")
            )

            // A registry download is a farm of symlinks into the shared source
            // cache, so a binary target at the package root arrives as a symlink
            // rather than a directory.
            let cachedFramework = root.appendingPathComponent("cache/example.package/Foo.xcframework")
            try await fileSystem.makeDirectory(
                at: cachedFramework.absolutePath, options: [.createTargetParentDirectories]
            )
            try await fileSystem.atomicWrite(
                validXCFrameworkInfoPlist(),
                to: cachedFramework.appendingPathComponent("Info.plist")
            )

            let downloadDir = try scratch
                .appendingPathComponent("registry/downloads")
                .appendingPathComponent(PinKind.registryDownloadSubpath(pin))
            try await writeCachedManifest(
                localBinaryTargetManifest(name: "Foo", path: "Foo.xcframework"),
                packageDir: downloadDir
            )
            let framework = downloadDir.appendingPathComponent("Foo.xcframework")
            try await fileSystem.createSymbolicLink(
                from: framework.absolutePath, to: cachedFramework.absolutePath
            )

            try await writeCachedManifest(emptyManifest(), packageDir: package)

            let resolved = ResolvedPins(originHash: "origin", pins: [pin], version: 3)

            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package, scratchDir: scratch, mirrors: MirrorConfig(), resolved: resolved, disableSandbox: false
            )

            let statePath = scratch.appendingPathComponent("workspace-state.json")
            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: statePath.absolutePath))
                    as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let artifacts = try #require(object["artifacts"] as? [[String: Any]])
            let artifact = try #require(artifacts.first)
            let packageRef = try #require(artifact["packageRef"] as? [String: Any])
            #expect(artifacts.count == 1)
            #expect(artifact["targetName"] as? String == "Foo")
            // The path stays inside the scratch directory rather than pointing at
            // the cache, matching what a source-control checkout records.
            #expect(artifact["path"] as? String == framework.path)
            #expect(packageRef["kind"] as? String == "registry")
            #expect(packageRef["identity"] as? String == "example.package")
        }
    }

    @Test
    func writeWorkspaceStateDoesNotFollowSymlinksOutOfTheScannedDirectory() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")

            // Only the path a manifest names is resolved through symlinks. Walking
            // a directory still refuses to follow links, so a link planted inside a
            // scanned directory cannot pull an artifact in from outside the tree.
            let outsideFramework = root.appendingPathComponent("outside/Escaped.xcframework")
            try await fileSystem.makeDirectory(
                at: outsideFramework.absolutePath, options: [.createTargetParentDirectories]
            )
            try await fileSystem.atomicWrite(
                validXCFrameworkInfoPlist(),
                to: outsideFramework.appendingPathComponent("Info.plist")
            )

            let vendor = package.appendingPathComponent("Vendor")
            try await fileSystem.makeDirectory(
                at: vendor.absolutePath, options: [.createTargetParentDirectories]
            )
            try await fileSystem.createSymbolicLink(
                from: vendor.appendingPathComponent("Escaped.xcframework").absolutePath,
                to: outsideFramework.absolutePath
            )

            try await writeCachedManifest(
                localBinaryTargetManifest(name: "Escaped", path: "Vendor"),
                packageDir: package
            )

            let resolved = ResolvedPins(originHash: "origin", pins: [], version: 3)

            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package, scratchDir: scratch, mirrors: MirrorConfig(), resolved: resolved, disableSandbox: false
            )

            let statePath = scratch.appendingPathComponent("workspace-state.json")
            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: statePath.absolutePath))
                    as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let artifacts = try #require(object["artifacts"] as? [[String: Any]])
            #expect(artifacts.isEmpty)
        }
    }

    @Test
    func restorePackageDownloadsAndAdvertisesRemoteBinaryArtifacts() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let pin = ResolvedPin(
                identity: "binary",
                kind: "remoteSourceControl",
                location: "https://github.com/example/binary.git",
                state: ResolvedState(
                    branch: nil,
                    revision: "abcdef1234567890",
                    version: "1.0.0"
                )
            )
            let artifactURL = "https://example.com/Foo.zip"

            let zipPath = try await makeXCFrameworkZip(root: root, targetName: "Foo")
            let checksum = try Hashing.sha256Hex(await fileSystem.readFile(at: zipPath.absolutePath))
            let archivePath = cache.binaryArtifactArchivePath(url: artifactURL, checksum: checksum)
            try await fileSystem.makeDirectory(
                at: archivePath.deletingLastPathComponent().absolutePath,
                options: [.createTargetParentDirectories]
            )
            try await fileSystem.write(
                await fileSystem.readFile(at: zipPath.absolutePath),
                to: archivePath
            )

            let sourcePath = try cache.sourcePath(pin: pin)
            try await writeMinimalPackageManifest(at: sourcePath, name: "Binary")
            try await fileSystem.atomicWrite(
                """
                // swift-tools-version: 6.0
                import PackageDescription
                let package = Package(name: "Binary", targets: [
                    .binaryTarget(name: "Foo", url: "\(artifactURL)", checksum: "\(checksum)")
                ])
                """,
                to: sourcePath.appendingPathComponent("Package.swift")
            )
            try await fileSystem.atomicWrite(
                pin.revision(),
                to: sourcePath.appendingPathComponent(
                    WorkspaceRestorer.sourceRevisionMarkerFilename)
            )
            try await writeMinimalPackageManifest(at: package, name: "Root")

            let resolved = ResolvedPins(originHash: "origin", pins: [pin], version: 3)
            try await WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                packageDir: package,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                resolved: resolved,
                progress: nil,
                disableSandbox: true
            )
            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package, scratchDir: scratch, mirrors: MirrorConfig(), resolved: resolved, disableSandbox: true
            )

            let statePath = scratch.appendingPathComponent("workspace-state.json")
            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: statePath.absolutePath))
                    as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let artifacts = try #require(object["artifacts"] as? [[String: Any]])
            let artifact = try #require(artifacts.first)
            let packageRef = try #require(artifact["packageRef"] as? [String: Any])
            let source = try #require(artifact["source"] as? [String: Any])
            let artifactPath = scratch
                .appendingPathComponent("artifacts/binary/Foo/Foo.xcframework")

            #expect(artifacts.count == 1)
            #expect(artifact["targetName"] as? String == "Foo")
            #expect(artifact["path"] as? String == artifactPath.path)
            #expect(packageRef["kind"] as? String == "remoteSourceControl")
            #expect(packageRef["location"] as? String == "https://github.com/example/binary.git")
            #expect(source["type"] as? String == "remote")
            #expect(source["url"] as? String == artifactURL)
            #expect(source["checksum"] as? String == checksum)
            #expect(try await fileSystem.exists(artifactPath.absolutePath))
        }
    }

    @Test
    func writeWorkspaceStateRecordsArtifactBundleTypes() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let pin = ResolvedPin(
                identity: "binary",
                kind: "remoteSourceControl",
                location: "https://github.com/example/binary.git",
                state: ResolvedState(
                    branch: nil,
                    revision: "abcdef1234567890",
                    version: "1.0.0"
                )
            )
            let artifactURL = "https://example.com/Foo.artifactbundle.zip"

            let zipPath = try await makeExecutableArtifactBundleZip(root: root, targetName: "Foo")
            let checksum = try Hashing.sha256Hex(await fileSystem.readFile(at: zipPath.absolutePath))
            let archivePath = cache.binaryArtifactArchivePath(url: artifactURL, checksum: checksum)
            try await fileSystem.makeDirectory(
                at: archivePath.deletingLastPathComponent().absolutePath,
                options: [.createTargetParentDirectories]
            )
            try await fileSystem.write(
                await fileSystem.readFile(at: zipPath.absolutePath),
                to: archivePath
            )

            let sourcePath = try cache.sourcePath(pin: pin)
            try await writeMinimalPackageManifest(at: sourcePath, name: "Binary")
            try await fileSystem.atomicWrite(
                """
                // swift-tools-version: 6.0
                import PackageDescription
                let package = Package(name: "Binary", targets: [
                    .binaryTarget(name: "Foo", url: "\(artifactURL)", checksum: "\(checksum)")
                ])
                """,
                to: sourcePath.appendingPathComponent("Package.swift")
            )
            try await fileSystem.atomicWrite(
                pin.revision(),
                to: sourcePath.appendingPathComponent(
                    WorkspaceRestorer.sourceRevisionMarkerFilename)
            )
            try await writeMinimalPackageManifest(at: package, name: "Root")

            let resolved = ResolvedPins(originHash: "origin", pins: [pin], version: 3)
            try await WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                packageDir: package,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                resolved: resolved,
                progress: nil,
                disableSandbox: true
            )
            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package, scratchDir: scratch, mirrors: MirrorConfig(), resolved: resolved, disableSandbox: true
            )

            let statePath = scratch.appendingPathComponent("workspace-state.json")
            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: statePath.absolutePath))
                    as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let artifacts = try #require(object["artifacts"] as? [[String: Any]])
            let artifact = try #require(artifacts.first)
            let kind = try #require(artifact["kind"] as? [String: Any])
            let typedArchive = try #require(kind["typedArtifactsArchive"] as? [String: Any])

            #expect(artifacts.count == 1)
            #expect(
                artifact["path"] as? String
                    == scratch.appendingPathComponent("artifacts/binary/Foo/Foo.artifactbundle").path
            )
            #expect(kind["artifactsArchive"] == nil)
            #expect(typedArchive["_0"] as? [String] == ["executable"])
        }
    }

    @Test
    func restorePackageRedownloadsRemoteBinaryArtifactWhenCachedArchiveChecksumMismatches()
        async throws
    {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let pin = ResolvedPin(
                identity: "binary",
                kind: "remoteSourceControl",
                location: "https://github.com/example/binary.git",
                state: ResolvedState(
                    branch: nil,
                    revision: "abcdef1234567890",
                    version: "1.0.0"
                )
            )
            let zipPath = try await makeXCFrameworkZip(root: root, targetName: "Foo")
            let artifactURL = zipPath.absoluteString
            let checksum = try Hashing.sha256Hex(await fileSystem.readFile(at: zipPath.absolutePath))
            let archivePath = cache.binaryArtifactArchivePath(url: artifactURL, checksum: checksum)
            try await fileSystem.makeDirectory(
                at: archivePath.deletingLastPathComponent().absolutePath,
                options: [.createTargetParentDirectories]
            )
            try await fileSystem.write(
                Data("stale archive".utf8),
                to: archivePath
            )

            let sourcePath = try cache.sourcePath(pin: pin)
            try await writeMinimalPackageManifest(at: sourcePath, name: "Binary")
            let checkout = scratch.appendingPathComponent("checkouts/binary")
            try await fileSystem.replaceWithCachedDirectory(source: sourcePath, destination: checkout)
            // The file URL exercises offline downloading below SwiftPM's HTTPS-only manifest validation.
            try await writeCachedManifest(
                binaryTargetManifest(name: "Foo", url: artifactURL, checksum: checksum),
                packageDir: checkout, disableSandbox: true
            )
            try await fileSystem.atomicWrite(
                pin.revision(),
                to: sourcePath.appendingPathComponent(
                    WorkspaceRestorer.sourceRevisionMarkerFilename)
            )
            try await writeMinimalPackageManifest(at: package, name: "Root")

            let resolved = ResolvedPins(originHash: "origin", pins: [pin], version: 3)
            try await WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                packageDir: package,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                resolved: resolved,
                progress: nil,
                disableSandbox: true
            )

            let artifactPath = scratch
                .appendingPathComponent("artifacts/binary/Foo/Foo.xcframework")
            // The re-downloaded archive is deleted once extracted; the cache keeps the artifact.
            #expect(try await !fileSystem.exists(archivePath.absolutePath))
            #expect(try await fileSystem.exists(artifactPath.absolutePath))
        }
    }

    @Test
    func restorePackageAfterNativeRunMovesPrivateCopiesAsideAndPurgesThem() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let pin = ResolvedPin(
                identity: "dependency",
                kind: "remoteSourceControl",
                location: "https://example.invalid/Dependency.git",
                state: ResolvedState(branch: nil, revision: "abcdef1234567890", version: "1.0.0")
            )
            let cachedSource = try cache.sourcePath(pin: pin)
            try await writeMinimalPackageManifest(at: cachedSource, name: "Dependency")
            try await fileSystem.atomicWrite(
                pin.revision(),
                to: cachedSource.appendingPathComponent(WorkspaceRestorer.sourceRevisionMarkerFilename)
            )
            let zipPath = try await makeXCFrameworkZip(root: root, targetName: "Foo")
            try await writeCachedManifest(
                localBinaryTargetManifest(name: "Foo", path: "Foo.zip"),
                packageDir: package,
                disableSandbox: true
            )
            try await fileSystem.write(
                await fileSystem.readFile(at: zipPath.absolutePath),
                to: package.appendingPathComponent("Foo.zip")
            )
            var resolved = ResolvedPins(originHash: "origin", pins: [pin], version: 3)
            let restore = { (resolved: ResolvedPins) in
                try await WorkspaceRestorer.restorePackage(
                    scratchDir: scratch,
                    packageDir: package,
                    cache: cache,
                    registryConfig: RegistryConfig(),
                    mirrors: MirrorConfig(),
                    resolved: resolved,
                    progress: nil,
                    disableSandbox: true
                )
            }
            try await restore(resolved)
            resolved.nativeOwnedCheckouts = try await NativeWorkspace.prepare(scratchDir: scratch)
            let checkout = scratch.appendingPathComponent("checkouts/Dependency")
            let artifact = scratch.appendingPathComponent("artifacts/package/Foo")
            #expect(fileSystem.isDirectoryAndNotSymlink(checkout))
            #expect(fileSystem.isDirectoryAndNotSymlink(artifact))

            try await restore(resolved)

            #expect(fileSystem.isSymlink(checkout))
            #expect(checkout.resolvingSymlinksInPath().path == cachedSource.resolvingSymlinksInPath().path)
            #expect(fileSystem.isSymlink(artifact))
            #expect(try await fileSystem.exists(artifact.appendingPathComponent("Foo.xcframework").absolutePath))
            #expect(try await fileSystem.contentsOfDirectory(at: checkout.deletingLastPathComponent())
                .map(\.lastPathComponent) == ["Dependency"])
            #expect(try await trashIsPurged(ScratchTrash(scratchDir: scratch)))
            #expect(try await fileSystem.exists(cachedSource.appendingPathComponent("Package.swift").absolutePath))
        }
    }

    @Test
    func restorePackageSerializesDuplicateLocalBinaryArchiveExtraction() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let zipPath = try await makeXCFrameworkZip(root: root, targetName: "Foo")
            let checksum = try Hashing.sha256Hex(await fileSystem.readFile(at: zipPath.absolutePath))
            try await writeCachedManifest(
                localBinaryTargetManifest(name: "Foo", path: "Foo.zip"),
                packageDir: package
            )
            try await fileSystem.write(
                await fileSystem.readFile(at: zipPath.absolutePath),
                to: package.appendingPathComponent("Foo.zip")
            )

            let resolved = ResolvedPins(originHash: "origin", pins: [], version: 3)
            async let first: Void = WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                packageDir: package,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                resolved: resolved,
                progress: nil
            )
            async let second: Void = WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                packageDir: package,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                resolved: resolved,
                progress: nil
            )
            _ = try await (first, second)

            let artifactPath = scratch
                .appendingPathComponent("artifacts/package/Foo/Foo.xcframework")
            let cachedArtifact = cache.binaryArtifactDirectory(
                identity: "package",
                targetName: "Foo",
                checksum: checksum
            )
            #expect(try await fileSystem.exists(artifactPath.absolutePath))
            #expect(try await fileSystem.exists(cachedArtifact.absolutePath))
        }
    }

    @Test
    func restorePackageIgnoresMacOSResourceForkShadowFramework() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("Package")
            let scratch = root.appendingPathComponent("scratch")
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let zipPath = try await makeXCFrameworkZip(
                root: root,
                targetName: "Foo",
                includeMacOSResourceFork: true
            )
            try await writeCachedManifest(
                localBinaryTargetManifest(name: "Foo", path: "Foo.zip"),
                packageDir: package
            )
            try await fileSystem.write(
                await fileSystem.readFile(at: zipPath.absolutePath),
                to: package.appendingPathComponent("Foo.zip")
            )

            let resolved = ResolvedPins(originHash: "origin", pins: [], version: 3)
            try await WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                packageDir: package,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                resolved: resolved,
                progress: nil
            )
            try await WorkspaceRestorer.writeWorkspaceState(
                packageDir: package, scratchDir: scratch, mirrors: MirrorConfig(), resolved: resolved, disableSandbox: false
            )

            let artifactPath = scratch
                .appendingPathComponent("artifacts/package/Foo/Foo.xcframework")
            let shadowPath = scratch
                .appendingPathComponent("artifacts/package/Foo/__MACOSX")
            #expect(try await fileSystem.exists(artifactPath.absolutePath))
            #expect(try await fileSystem.exists(artifactPath.appendingPathComponent("Info.plist").absolutePath))
            #expect(try await !fileSystem.exists(shadowPath.absolutePath))

            let statePath = scratch.appendingPathComponent("workspace-state.json")
            let state = try #require(
                try JSONSerialization.jsonObject(
                    with: await fileSystem.readFile(at: statePath.absolutePath))
                    as? [String: Any])
            let object = try #require(state["object"] as? [String: Any])
            let artifacts = try #require(object["artifacts"] as? [[String: Any]])
            let artifact = try #require(artifacts.first)
            #expect(artifacts.count == 1)
            #expect(artifact["path"] as? String == artifactPath.path)
        }
    }

    private func writeGitPackageWithRequiredSubmodule(
        packageRepo: URL,
        submoduleRepo: URL
    ) async throws -> String {
        try await fileSystem.makeDirectory(
            at: submoduleRepo.appendingPathComponent("src").absolutePath,
            options: [.createTargetParentDirectories]
        )
        try await fileSystem.makeDirectory(
            at: submoduleRepo.appendingPathComponent("sharpyuv").absolutePath,
            options: [.createTargetParentDirectories]
        )
        try await fileSystem.atomicWrite(
            "void webp_decode(void) {}\n",
            to: submoduleRepo.appendingPathComponent("src/decode.c")
        )
        try await fileSystem.atomicWrite(
            "void webp_sharpyuv(void) {}\n",
            to: submoduleRepo.appendingPathComponent("sharpyuv/sharpyuv.c")
        )
        try await SystemProcess.run(
            "/usr/bin/git", ["init", "-q"], workingDirectory: submoduleRepo
        )
        try await commitAll(in: submoduleRepo, message: "initial")

        try await fileSystem.makeDirectory(
            at: packageRepo.appendingPathComponent("include").absolutePath,
            options: [.createTargetParentDirectories]
        )
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version:5.0
            import PackageDescription

            let package = Package(
                name: "libwebp",
                products: [
                    .library(name: "libwebp", targets: ["libwebp"]),
                ],
                targets: [
                    .target(
                        name: "libwebp",
                        path: ".",
                        sources: ["libwebp/src", "libwebp/sharpyuv"],
                        publicHeadersPath: "include"
                    ),
                ]
            )
            """,
            to: packageRepo.appendingPathComponent("Package.swift")
        )
        try await fileSystem.atomicWrite(
            "void webp_decode(void);\n",
            to: packageRepo.appendingPathComponent("include/webp.h")
        )
        try await SystemProcess.run(
            "/usr/bin/git", ["init", "-q"], workingDirectory: packageRepo
        )
        try await SystemProcess.run(
            "/usr/bin/git",
            [
                "-c", "protocol.file.allow=always",
                "submodule", "add", "-q", submoduleRepo.path, "libwebp",
            ],
            workingDirectory: packageRepo
        )
        try await commitAll(in: packageRepo, message: "initial")
        return try await SystemProcess.output(
            "/usr/bin/git", ["rev-parse", "HEAD"], workingDirectory: packageRepo
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func initCommittedGitRepository(at repo: URL) async throws -> String {
        try await SystemProcess.run("/usr/bin/git", ["init", "-q"], workingDirectory: repo)
        try await commitAll(in: repo, message: "initial")
        return try await SystemProcess.output(
            "/usr/bin/git", ["rev-parse", "HEAD"], workingDirectory: repo
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commitAll(in repo: URL, message: String) async throws {
        try await SystemProcess.run("/usr/bin/git", ["add", "."], workingDirectory: repo)
        try await SystemProcess.run(
            "/usr/bin/git",
            [
                "-c", "user.name=Repro",
                "-c", "user.email=repro@example.com",
                "commit", "-q", "-m", message,
            ],
            workingDirectory: repo
        )
    }

    private func writeGitPackageWithBrokenSubmodule(at repo: URL) async throws -> String {
        try await writeMinimalPackageManifest(at: repo, name: "BrokenSubmodule")
        try await fileSystem.write(
            Data("public enum BrokenSubmodule {}\n".utf8),
            to: repo.appendingPathComponent("Sources/BrokenSubmodule/BrokenSubmodule.swift")
        )
        try await SystemProcess.run(
            "/bin/ln", ["-s", "DevOnly/ruby", ".ruby_version"], workingDirectory: repo
        )
        try await SystemProcess.run("/usr/bin/git", ["init", "-q"], workingDirectory: repo)
        try await SystemProcess.run("/usr/bin/git", ["add", "."], workingDirectory: repo)
        try await SystemProcess.run(
            "/usr/bin/git",
            [
                "-c", "user.name=Repro",
                "-c", "user.email=repro@example.com",
                "commit", "-q", "-m", "initial",
            ],
            workingDirectory: repo
        )
        try await SystemProcess.run(
            "/usr/bin/git",
            [
                "update-index", "--add", "--cacheinfo",
                "160000,1111111111111111111111111111111111111111,DevOnly",
            ],
            workingDirectory: repo
        )
        try await SystemProcess.run(
            "/usr/bin/git",
            [
                "-c", "user.name=Repro",
                "-c", "user.email=repro@example.com",
                "commit", "-q", "-m", "broken-submodule",
            ],
            workingDirectory: repo
        )
        return try await SystemProcess.output(
            "/usr/bin/git", ["rev-parse", "HEAD"], workingDirectory: repo
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makeExecutableArtifactBundleZip(root: URL, targetName: String) async throws -> URL {
        let archiveRoot = root.appendingPathComponent("archive")
        try await makeExecutableArtifactBundle(
            at: archiveRoot.appendingPathComponent("\(targetName).artifactbundle"),
            targetName: targetName
        )
        let zipPath = root.appendingPathComponent("\(targetName).artifactbundle.zip")
        try await SystemProcess.run(
            "/usr/bin/zip",
            ["-qry", zipPath.path, "\(targetName).artifactbundle"],
            workingDirectory: archiveRoot
        )
        return zipPath
    }

    private func makeExecutableArtifactBundle(at bundle: URL, targetName: String) async throws {
        let binary = bundle.appendingPathComponent("\(targetName)/bin/\(targetName)")
        try await fileSystem.makeDirectory(
            at: binary.deletingLastPathComponent().absolutePath,
            options: [.createTargetParentDirectories]
        )
        try await fileSystem.atomicWrite("#!/bin/sh\n", to: binary)
        try await fileSystem.atomicWrite(
            """
            {
              "schemaVersion": "1.0",
              "artifacts": {
                "\(targetName)": {
                  "type": "executable",
                  "version": "1.0.0",
                  "variants": [
                    {
                      "path": "\(targetName)/bin/\(targetName)",
                      "supportedTriples": ["arm64-apple-macosx"]
                    }
                  ]
                }
              }
            }
            """,
            to: bundle.appendingPathComponent("info.json")
        )
    }

    private func makeXCFrameworkZip(
        root: URL,
        targetName: String,
        includeMacOSResourceFork: Bool = false
    ) async throws -> URL {
        let archiveRoot = root.appendingPathComponent("archive")
        let framework = archiveRoot.appendingPathComponent("\(targetName).xcframework")
        try await fileSystem.makeDirectory(at: framework.absolutePath, options: [.createTargetParentDirectories])
        try await fileSystem.atomicWrite(
            validXCFrameworkInfoPlist(),
            to: framework.appendingPathComponent("Info.plist")
        )
        let zipPath = root.appendingPathComponent("\(targetName).zip")
        var zipArguments = ["-qry", zipPath.path, "\(targetName).xcframework"]
        if includeMacOSResourceFork {
            let shadow = archiveRoot
                .appendingPathComponent("__MACOSX")
                .appendingPathComponent("\(targetName).xcframework")
            try await fileSystem.makeDirectory(
                at: shadow.absolutePath, options: [.createTargetParentDirectories]
            )
            try await fileSystem.atomicWrite(
                "shadow",
                to: shadow.appendingPathComponent("._Info.plist")
            )
            zipArguments.append("__MACOSX")
        }
        try await SystemProcess.run(
            "/usr/bin/zip",
            zipArguments,
            workingDirectory: archiveRoot
        )
        return zipPath
    }

    private func validXCFrameworkInfoPlist() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>AvailableLibraries</key>
          <array>
            <dict>
              <key>LibraryIdentifier</key>
              <string>macos-arm64</string>
              <key>LibraryPath</key>
              <string>Foo.framework</string>
              <key>SupportedArchitectures</key>
              <array>
                <string>arm64</string>
              </array>
              <key>SupportedPlatform</key>
              <string>macos</string>
            </dict>
          </array>
        </dict>
        </plist>
        """
    }

    private func binaryTargetManifest(name: String, url: String, checksum: String) -> [String: Any] {
        [
            "name": "BinaryPackage",
            "dependencies": [],
            "products": [],
            "targets": [
                [
                    "name": name,
                    "type": "binary",
                    "url": url,
                    "checksum": checksum,
                    "dependencies": [],
                    "exclude": [],
                    "resources": [],
                    "settings": [],
                ],
            ],
        ]
    }

    private func localBinaryTargetManifest(name: String, path: String) -> [String: Any] {
        [
            "name": "BinaryPackage",
            "dependencies": [],
            "products": [],
            "targets": [
                [
                    "name": name,
                    "type": "binary",
                    "path": path,
                    "dependencies": [],
                    "exclude": [],
                    "resources": [],
                    "settings": [],
                ],
            ],
        ]
    }

    @Test(arguments: ["example/package/1.1.4", "localhost-12345678/example/package/1.1.4"])
    func cacheNativeRegistryDownloadsSeedsTheCacheAndLinksTheDownloadBack(subpath: String) async throws {
        try await withLocalHTTPServer { server in
            try await withTemporaryDirectory { root in
                let checksum = "c944238d439d1d98c9a2f81200299429de52108fee1d82ef395f0a158f6cc77f"
                server.respond(
                    to: "/example/package/1.1.4",
                    with: [
                        .ok(
                            """
                            {"resources":[{"name":"source-archive","type":"application/zip",\
                            "checksum":"\(checksum)"}]}
                            """
                        ),
                    ]
                )

                let scratch = root.appendingPathComponent("scratch")
                let download = scratch.appendingPathComponent("registry/downloads/\(subpath)")
                try await writeMinimalPackageManifest(at: download, name: "Package")
                try await fileSystem.atomicWrite(
                    JSONFormatter.prettyData([
                        "version": 7,
                        "object": [
                            "dependencies": [[
                                "packageRef": ["identity": "example.package", "kind": "registry"],
                                "state": ["name": "registryDownload", "version": "1.1.4"],
                                "subpath": subpath,
                            ]],
                            "artifacts": [],
                        ],
                    ]),
                    to: scratch.appendingPathComponent("workspace-state.json")
                )
                let cache = try await Cache(root: root.appendingPathComponent("cache"))
                let registryConfig = try await RegistryConfig.load(
                    packageDir: root,
                    configPath: nil,
                    defaultRegistryURL: server.url(path: "").absoluteString
                )
                let pin = ResolvedPin(
                    identity: "example.package",
                    kind: "registry",
                    location: "",
                    state: .init(branch: nil, revision: nil, version: "1.1.4")
                )

                try await WorkspaceRestorer.cacheNativeRegistryDownloads(
                    scratchDir: scratch,
                    cache: cache,
                    registryConfig: registryConfig,
                    resolved: ResolvedPins(originHash: nil, pins: [pin], version: 3)
                )

                let cached = cache.registrySourcePath(
                    identity: "example.package",
                    version: "1.1.4",
                    registryURL: server.url(path: "").absoluteString
                )
                #expect(
                    try await WorkspaceRestorer.cachedRegistrySourceIsUsable(
                        cached, expectedChecksum: checksum
                    )
                )
                // The workspace keeps a real registry root whose entries point into the cache, the
                // layout Xcode expects from a registry download.
                #expect(fileSystem.isDirectoryAndNotSymlink(download))
                #expect(fileSystem.isSymlink(download.appendingPathComponent("Package.swift")))

                try await writeMinimalPackageManifest(at: root, name: "Root")
                try await fileSystem.removePath(download)
                try await WorkspaceRestorer.restorePackage(
                    scratchDir: scratch, packageDir: root, cache: cache, registryConfig: registryConfig,
                    mirrors: MirrorConfig(), resolved: ResolvedPins(originHash: nil, pins: [pin], version: 3),
                    progress: nil, disableSandbox: true
                )
                #expect(try await fileSystem.exists(download.appendingPathComponent("Package.swift").absolutePath))
                try await WorkspaceRestorer.writeWorkspaceState(
                    packageDir: root, scratchDir: scratch, mirrors: MirrorConfig(),
                    resolved: ResolvedPins(originHash: nil, pins: [pin], version: 3), disableSandbox: true
                )
                let workspace = try #require(
                    JSONSerialization.jsonObject(
                        with: try await fileSystem
                            .readFile(at: scratch.appendingPathComponent("workspace-state.json").absolutePath)
                    ) as? [String: Any]
                )
                let object = try #require(workspace["object"] as? [String: Any])
                let dependencies = try #require(object["dependencies"] as? [[String: Any]])
                #expect(dependencies.first?["subpath"] as? String == subpath)
            }
        }
    }

    @Test
    func cacheNativeRegistryDownloadsLeavesTheDownloadWhenTheChecksumIsUnavailable() async throws {
        try await withLocalHTTPServer { server in
            try await withTemporaryDirectory { root in
                server.respond(to: "/example/package/1.1.4", with: [.status(404)])

                let scratch = root.appendingPathComponent("scratch")
                let download = scratch.appendingPathComponent("registry/downloads/example/package/1.1.4")
                try await writeMinimalPackageManifest(at: download, name: "Package")
                let cache = try await Cache(root: root.appendingPathComponent("cache"))
                let registryConfig = try await RegistryConfig.load(
                    packageDir: root,
                    configPath: nil,
                    defaultRegistryURL: server.url(path: "").absoluteString
                )
                let pin = ResolvedPin(
                    identity: "example.package",
                    kind: "registry",
                    location: "",
                    state: .init(branch: nil, revision: nil, version: "1.1.4")
                )

                try await WorkspaceRestorer.cacheNativeRegistryDownloads(
                    scratchDir: scratch,
                    cache: cache,
                    registryConfig: registryConfig,
                    resolved: ResolvedPins(originHash: nil, pins: [pin], version: 3)
                )

                #expect(fileSystem.isDirectoryAndNotSymlink(download))
                #expect(
                    try await fileSystem.exists(
                        download.appendingPathComponent("Package.swift").absolutePath
                    )
                )
                #expect(
                    try await !WorkspaceRestorer.cachedRegistrySourceExists(
                        cacheRoot: cache.root,
                        registryConfig: registryConfig,
                        pin: pin
                    )
                )
            }
        }
    }

    @Test
    func restorePackageDoesNotFallBackToTheOriginalWhenTheMirrorFails() async throws {
        try await withTemporaryDirectory { root in
            let repo = root.appendingPathComponent("Dependency")
            try await writeMinimalPackageManifest(at: repo, name: "Dependency")
            let revision = try await initCommittedGitRepository(at: repo)
            let mirror = "file://\(root.appendingPathComponent("missing/Dependency.git").path)"
            let pin = ResolvedPin(
                identity: "dependency",
                kind: "localSourceControl",
                location: repo.path,
                state: ResolvedState(branch: nil, revision: revision, version: nil)
            )

            let error = await #expect(throws: (any Error).self) {
                try await WorkspaceRestorer.restorePackage(
                    scratchDir: root.appendingPathComponent("scratch"),
                    cache: try await Cache(root: root.appendingPathComponent("cache")),
                    registryConfig: RegistryConfig(),
                    mirrors: MirrorConfig([repo.path: mirror]),
                    resolved: ResolvedPins(originHash: nil, pins: [pin], version: 3),
                    progress: nil,
                    disableSandbox: true
                )
            }

            let message = String(describing: try #require(error))
            #expect(message.contains("from \(mirror) (mirror of \(repo.path))"))
        }
    }

    @Test
    func restorePackageFetchesARegistryDependencyMirroredToSourceControl() async throws {
        try await withTemporaryDirectory { root in
            let repo = root.appendingPathComponent("dependency-mirror")
            try await writeMinimalPackageManifest(at: repo, name: "Dependency")
            let revision = try await initCommittedGitRepository(at: repo)
            let mirrors = MirrorConfig(["acme.dependency": "file://\(repo.path)"])
            // What SwiftPM writes for `.package(id: "acme.dependency", ...)` mirrored to git.
            let pin = ResolvedPin(
                identity: "dependency-mirror",
                kind: "remoteSourceControl",
                location: "acme.dependency",
                state: ResolvedState(branch: nil, revision: revision, version: "1.0.0")
            )
            let scratch = root.appendingPathComponent("scratch")

            try await WorkspaceRestorer.restorePackage(
                scratchDir: scratch,
                cache: try await Cache(root: root.appendingPathComponent("cache")),
                registryConfig: RegistryConfig(),
                mirrors: mirrors,
                resolved: ResolvedPins(originHash: nil, pins: [pin], version: 3),
                progress: nil,
                disableSandbox: true
            )

            #expect(mirrors.isConsistent(with: pin))
            #expect(
                try await fileSystem.exists(
                    scratch.appendingPathComponent("checkouts/dependency-mirror/Package.swift").absolutePath
                )
            )
        }
    }

    @Test
    func cacheNativeSourceCheckoutsFindsTheCheckoutSwiftPMNamedAfterTheMirror() async throws {
        try await withTemporaryDirectory { root in
            let scratch = root.appendingPathComponent("scratch")
            let checkout = scratch.appendingPathComponent("checkouts/Dependency-Mirror")
            try await writeMinimalPackageManifest(at: checkout, name: "Dependency")
            let revision = try await initCommittedGitRepository(at: checkout)
            let original = "https://example.com/Dependency.git"
            let pin = ResolvedPin(
                identity: "dependency-mirror",
                kind: "remoteSourceControl",
                location: original,
                state: .init(branch: nil, revision: revision, version: "1.0.0")
            )
            let cache = try await Cache(root: root.appendingPathComponent("cache"))

            try await WorkspaceRestorer.cacheNativeSourceCheckouts(
                scratchDir: scratch,
                cache: cache,
                mirrors: MirrorConfig([original: "https://proxy.example/Dependency-Mirror.git"]),
                resolved: ResolvedPins(originHash: nil, pins: [pin], version: 3)
            )

            #expect(fileSystem.isSymlink(checkout))
            #expect(
                try await fileSystem.exists(
                    cache.sourcePath(pin: pin).appendingPathComponent("Package.swift").absolutePath
                )
            )
        }
    }

    @Test
    func cacheNativeSourceCheckoutsLinksACheckoutTheCacheAlreadyHolds() async throws {
        try await withTemporaryDirectory { root in
            let revision = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            let pin = ResolvedPin(
                identity: "dependency",
                kind: "remoteSourceControl",
                location: "https://example.com/Dependency.git",
                state: .init(branch: nil, revision: revision, version: "1.0.0")
            )
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let cached = try cache.sourcePath(pin: pin)
            try await writeMinimalPackageManifest(at: cached, name: "Dependency")
            try await fileSystem.atomicWrite(
                revision,
                to: cached.appendingPathComponent(WorkspaceRestorer.sourceRevisionMarkerFilename)
            )

            let scratch = root.appendingPathComponent("scratch")
            let checkout = scratch.appendingPathComponent("checkouts/Dependency")
            try await writeMinimalPackageManifest(at: checkout, name: "Dependency")
            try await fileSystem.atomicWrite(
                revision, to: checkout.appendingPathComponent(WorkspaceRestorer.sourceRevisionMarkerFilename)
            )

            try await WorkspaceRestorer.cacheNativeSourceCheckouts(
                scratchDir: scratch,
                cache: cache,
                mirrors: MirrorConfig(),
                resolved: ResolvedPins(originHash: nil, pins: [pin], version: 3)
            )

            #expect(fileSystem.isSymlink(checkout))
            #expect(
                try await fileSystem.exists(
                    checkout.appendingPathComponent("Package.swift").absolutePath
                )
            )
        }
    }

    /// Native SPM does not initialize submodules that are not referenced by the Swift package
    /// manifest. Such packages have a .gitmodules entry but no corresponding directory in the
    /// checkout. cacheNativeSourceCheckouts must still move these checkouts to the source cache
    /// so subsequent runs use symlinks instead of triggering a native resolve on every call
    @Test
    func cacheNativeSourceCheckoutsCachesCheckoutWithUninitializedOptionalSubmodule() async throws {
        try await withTemporaryDirectory { root in
            let scratch = root.appendingPathComponent("scratch")
            let checkout = scratch.appendingPathComponent("checkouts/OptionalSubmodulePackage")
            try await writeMinimalPackageManifest(at: checkout, name: "OptionalSubmodulePackage")
            try await fileSystem.atomicWrite(
                "[submodule \"extras/companion\"]\n\tpath = extras/companion\n\turl = https://example.com/companion.git\n",
                to: checkout.appendingPathComponent(".gitmodules")
            )
            let revision = try await initCommittedGitRepository(at: checkout)
            let pin = ResolvedPin(
                identity: "optional-submodule-package",
                kind: "remoteSourceControl",
                location: "https://example.com/OptionalSubmodulePackage.git",
                state: .init(branch: nil, revision: revision, version: "1.0.0")
            )
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            try await WorkspaceRestorer.cacheNativeSourceCheckouts(
                scratchDir: scratch,
                cache: cache,
                mirrors: MirrorConfig(),
                resolved: ResolvedPins(originHash: nil, pins: [pin], version: 3)
            )

            #expect(fileSystem.isSymlink(checkout))
            let cached = try cache.sourcePath(pin: pin)
            #expect(try await fileSystem.exists(cached.appendingPathComponent("Package.swift").absolutePath))
        }
    }
}
