import FileSystem
import FileSystemTesting
import Foundation
import Synchronization
import Testing
@testable import SwifterPMCore
#if canImport(TestCoverageAttribution)
    import TestCoverageAttribution
#endif

@Suite(.coverageAttribution)
struct ResolveTests {
    @Test(.inTemporaryDirectory, arguments: [false, true], [false, true])
    func forcedRegistryInstallReplacesRetainedVersion(downgrade: Bool, warmCache: Bool) async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        try await withLocalHTTPServer { server in
            // A unique scope keeps native SwiftPM's registry fingerprints isolated.
            let scope = "test" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let identity = "\(scope).dependency"
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            let manifest = try await fileSystem.readFile(at: dependency.appendingPathComponent("Package.swift").absolutePath)
            server.respond(to: "/availability", with: [.ok("")])
            server.respond(to: "/\(scope)/dependency", with: [.init(
                statusCode: 200,
                headers: ["Content-Type": "application/json", "Content-Version": "1"],
                body: #"{"releases":{"1.0.0":{},"2.0.0":{}}}"#
            )])
            for version in ["1.0.0", "2.0.0"] {
                try await fileSystem.atomicWrite(version, to: dependency.appendingPathComponent("version.txt"))
                let archive = root.appendingPathComponent("dependency-\(version).zip")
                try await SystemProcess.run("zip", ["-qr", archive.path, "."], workingDirectory: dependency)
                let archiveData = try await fileSystem.readFile(at: archive.absolutePath)
                let checksum = Hashing.sha256Hex(archiveData)
                let path = "/\(scope)/dependency/\(version)"
                server.respond(to: path, with: [.init(
                    statusCode: 200,
                    headers: ["Content-Type": "application/json", "Content-Version": "1"],
                    body: """
                    {"id":"\(identity)","version":"\(version)","resources":[
                        {"name":"source-archive","type":"application/zip","checksum":"\(checksum)"}
                    ]}
                    """
                )])
                server.respond(to: path + "/Package.swift", with: [.init(
                    statusCode: 200,
                    headers: ["Content-Type": "text/x-swift", "Content-Version": "1"],
                    data: manifest
                )])
                server.respond(to: path + ".zip", with: [.init(
                    statusCode: 200,
                    headers: ["Content-Type": "application/zip", "Content-Version": "1"],
                    data: archiveData
                )])
            }
            let package = root.appendingPathComponent("App")
            let oldVersion = downgrade ? "2.0.0" : "1.0.0"
            let newVersion = downgrade ? "1.0.0" : "2.0.0"
            func writeManifest(version: String) async throws {
                try await fileSystem.atomicWrite(
                    """
                    // swift-tools-version: 6.0
                    import PackageDescription
                    let package = Package(name: "App", dependencies: [
                        .package(id: "\(identity)", exact: "\(version)"),
                    ])
                    """,
                    to: package.appendingPathComponent("Package.swift")
                )
            }
            var request = SwifterPMResolutionRequest(
                packageDirectory: package,
                cacheDirectory: root.appendingPathComponent("cache"),
                defaultRegistryURL: server.url(path: "").absoluteString,
                disableSandbox: true,
                quiet: true
            )
            try await writeManifest(version: oldVersion)
            _ = try await SwifterPM().resolve(request)

            // Produce a valid new lockfile in a separate workspace, as another
            // developer would, while keeping CI's previous workspace intact.
            try await writeManifest(version: newVersion)
            let lockfile = package.appendingPathComponent("Package.resolved")
            try await fileSystem.remove(lockfile.absolutePath)
            var updated = request
            updated.scratchDirectory = root.appendingPathComponent("fresh-workspace")
            if !warmCache { updated.cacheDirectory = root.appendingPathComponent("fresh-cache") }
            _ = try await SwifterPM().resolve(updated)
            let originalLockfile = try await fileSystem.readFile(at: lockfile.absolutePath)
            let statePath = package.appendingPathComponent(".build/workspace-state.json")
            #expect(try await fileSystem.readTextFile(at: statePath.absolutePath).contains(oldVersion))

            request.forceResolvedVersions = true
            let result = try await SwifterPM().resolve(request)
            #expect(result.pins.first?.version == newVersion)
            #expect(try await fileSystem.readFile(at: lockfile.absolutePath) == originalLockfile)
            let state = try JSONSerialization.jsonObject(with: await fileSystem.readFile(at: statePath.absolutePath))
                as? [String: Any]
            let dependencies = (state?["object"] as? [String: Any])?["dependencies"] as? [[String: Any]]
            #expect((dependencies?.first?["state"] as? [String: Any])?["version"] as? String == newVersion)
            // The restore lays the download out where native SwiftPM put the same version in
            // the fresh workspace, which a cache miss resolved natively.
            let nativeStatePath = root.appendingPathComponent("fresh-workspace/workspace-state.json")
            let nativeState = try JSONSerialization.jsonObject(
                with: await fileSystem.readFile(at: nativeStatePath.absolutePath)
            ) as? [String: Any]
            let nativeSubpath = try #require(
                ((nativeState?["object"] as? [String: Any])?["dependencies"] as? [[String: Any]])?.first?["subpath"] as? String
            )
            #expect(dependencies?.first?["subpath"] as? String == nativeSubpath)
            let restoredSource = package.appendingPathComponent(".build/registry/downloads/\(nativeSubpath)")
            #expect(try await fileSystem.readTextFile(at: restoredSource.appendingPathComponent("version.txt").absolutePath) == newVersion)

            // An empty cache and scratch must follow the same locked-install contract.
            request.cacheDirectory = root.appendingPathComponent("empty-cache")
            request.scratchDirectory = root.appendingPathComponent("empty-workspace")
            let fresh = try await SwifterPM().resolve(request)
            #expect(fresh.pins == result.pins)
            #expect(try await fileSystem.readFile(at: lockfile.absolutePath) == originalLockfile)

            // Repairing derived state must never make an actually stale lockfile valid.
            try await writeManifest(version: oldVersion)
            request.cacheDirectory = root.appendingPathComponent("invalid-cache")
            let error = await #expect(throws: ToolError.self) {
                try await SwifterPM().resolve(request)
            }
            #expect(error?.description.contains("out-of-date") == true)
            #expect(try await fileSystem.readFile(at: lockfile.absolutePath) == originalLockfile)
        }
    }

    /// Native SwiftPM sends `SWIFTPM_SOURCE_CONTROL_TOKEN` to every binary artifact host, so a cold resolution must
    /// hand it only host-scoped entries in a private netrc file, as SwifterPM's own downloads scope the token.
    @Test(.inTemporaryDirectory)
    func coldResolutionScopesTheSourceControlTokenForNativeSwiftPM() async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        let dependency = root.appendingPathComponent("Dependency")
        try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
        try await initGitDependency(at: dependency, tags: ["1.0.0"])
        let package = root.appendingPathComponent("App")
        try await writeAppPackageManifest(at: package, dependencyURL: dependency.absoluteString)

        let bin = root.appendingPathComponent("bin")
        let log = root.appendingPathComponent("native-environment")
        try await fileSystem.atomicWrite(
            #"""
            #!/bin/sh
            case " $* " in
              *" resolve "*)
                file=''
                previous=''
                for argument in "$@"; do
                  if [ "$previous" = --netrc-file ]; then file=$(cat "$argument"); fi
                  previous=$argument
                done
                printf 'token=%s\nnetrc=%s\nfile=%s\n' "${SWIFTPM_SOURCE_CONTROL_TOKEN:-}" "${SWIFTPM_NETRC_DATA:-}" "$file" \
                  >> "$SWIFTERPM_TEST_LOG"
                ;;
            esac
            exec "$SWIFTERPM_TEST_NATIVE_SWIFT" "$@"
            """#,
            to: bin.appendingPathComponent("swift")
        )
        try await SystemProcess.run("/bin/chmod", ["+x", bin.appendingPathComponent("swift").path])
        var environment = ProcessInfo.processInfo.environment
        environment["SWIFTPM_NETRC_DATA"] = nil
        environment["SWIFTERPM_SOURCE_CONTROL_TOKEN_HOSTS"] = nil
        environment["SWIFTPM_MIRROR_CONFIG"] = nil
        environment["HOME"] = root.path
        environment["PATH"] = "\(bin.path):\(environment["PATH"] ?? "/usr/bin:/bin")"
        environment["SWIFTERPM_TEST_NATIVE_SWIFT"] = try await SystemProcess.output("/usr/bin/which", ["swift"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        environment["SWIFTERPM_TEST_LOG"] = log.path
        environment["SWIFTPM_SOURCE_CONTROL_TOKEN"] = "s3cret"

        _ = try await Environment.$values.withValue(environment) {
            try await SwifterPM().resolve(SwifterPMResolutionRequest(
                packageDirectory: package,
                cacheDirectory: root.appendingPathComponent("cache"),
                netrc: .init(isEnabled: false, disableKeychain: true),
                disableSandbox: true,
                manifestEnvironment: environment,
                quiet: true
            ))
        }

        let received = try await fileSystem.readTextFile(at: log.absolutePath)
        #expect(
            received == "token=\nnetrc=\nfile=machine api.github.com login token password s3cret\n"
                + "machine github.com login token password s3cret\n"
        )
    }

    /// SwiftPM evaluates every manifest with its own environment, so a dependency's manifest could read a credential
    /// from it and put it in a binary target URL. Credentials must reach native SwiftPM through a private netrc file.
    @Test(.inTemporaryDirectory)
    func dependencyManifestsCannotReadHTTPCredentials() async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        let dependency = root.appendingPathComponent("Dependency")
        let log = root.appendingPathComponent("manifest-environment")
        try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: 6.0
            import Foundation
            import PackageDescription
            let seen = ProcessInfo.processInfo.environment
                .filter { $0.value.contains("s3cret") || $0.value.contains("n3trc") }
                .map { "\\($0.key)\\n" }.sorted().joined()
            let handle = FileManager.default.fileExists(atPath: \(String(reflecting: log.path)))
                ? FileHandle(forWritingAtPath: \(String(reflecting: log.path)))!
                : { FileManager.default.createFile(atPath: \(String(reflecting: log.path)), contents: nil)
                    return FileHandle(forWritingAtPath: \(String(reflecting: log.path)))! }()
            handle.seekToEndOfFile()
            handle.write(("evaluated\\n" + seen).data(using: .utf8)!)
            let package = Package(
                name: "Dependency",
                products: [.library(name: "Dependency", targets: ["Dependency"])],
                targets: [.target(name: "Dependency")]
            )
            """,
            to: dependency.appendingPathComponent("Package.swift")
        )
        try await initGitDependency(at: dependency, tags: ["1.0.0"])
        let package = root.appendingPathComponent("App")
        try await writeAppPackageManifest(at: package, dependencyURL: dependency.absoluteString)

        var environment = ProcessInfo.processInfo.environment
        environment["SWIFTERPM_SOURCE_CONTROL_TOKEN_HOSTS"] = nil
        environment["SWIFTPM_MIRROR_CONFIG"] = nil
        environment["HOME"] = root.path
        environment["SWIFTPM_SOURCE_CONTROL_TOKEN"] = "s3cret"
        environment["SWIFTPM_NETRC_DATA"] = "machine artifacts.example.com login me password n3trc"
        var request = SwifterPMResolutionRequest(
            packageDirectory: package,
            cacheDirectory: root.appendingPathComponent("cache"),
            netrc: .init(isEnabled: false, disableKeychain: true),
            disableSandbox: true,
            manifestEnvironment: environment,
            quiet: true
        )

        try await Environment.$values.withValue(environment) {
            _ = try await SwifterPM().resolve(request)
            request.forceResolvedVersions = true
            _ = try await SwifterPM().resolve(request)
        }

        let seen = try await fileSystem.readTextFile(at: log.absolutePath)
        #expect(seen.hasPrefix("evaluated\n"))
        #expect(Set(seen.split(separator: "\n")) == ["evaluated"])
    }

    @Test(.inTemporaryDirectory)
    func warmValidationReusesManifestsWhenFetchCredentialsRotate() async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        let dependency = root.appendingPathComponent("Dependency")
        try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
        try await initGitDependency(at: dependency, tags: ["1.0.0", "2.0.0"])
        let package = root.appendingPathComponent("App")
        try await writeAppPackageManifest(at: package, dependencyURL: dependency.absoluteString)
        let manifestPath = package.appendingPathComponent("Package.swift")
        let evaluation = root.appendingPathComponent("manifest-evaluation")
        let manifest = try await fileSystem.readTextFile(at: manifestPath.absolutePath)
        try await fileSystem.atomicWrite(
            manifest + """

            import Foundation
            try UUID().uuidString.write(toFile: \(String(reflecting: evaluation.path)), atomically: true, encoding: .utf8)
            """,
            to: manifestPath
        )

        let nativeSwift = try await SystemProcess.output("/usr/bin/which", ["swift"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bin = root.appendingPathComponent("bin")
        let wrapper = bin.appendingPathComponent("swift")
        let fetchLog = root.appendingPathComponent("fetch-authentication")
        try await fileSystem.atomicWrite(
            #"""
            #!/bin/sh
            case " $* " in
              *" resolve "*)
                case " $* " in
                  *" --force-resolved-versions "*) ;;
                  *)
                    test -n "${GITHUB_TOKEN:-}" || exit 91
                    printf 'credentials available\n' >> "$SWIFTERPM_TEST_FETCH_LOG"
                    ;;
                esac
                ;;
            esac
            exec "$SWIFTERPM_TEST_NATIVE_SWIFT" "$@"
            """#,
            to: wrapper
        )
        try await SystemProcess.run("/bin/chmod", ["+x", wrapper.path])
        var manifestEnvironment = ProcessInfo.processInfo.environment
        manifestEnvironment["GITHUB_TOKEN"] = nil
        manifestEnvironment["ACTIONS_ID_TOKEN_REQUEST_TOKEN"] = nil
        manifestEnvironment["PATH"] = "\(bin.path):\(manifestEnvironment["PATH"] ?? "/usr/bin:/bin")"
        manifestEnvironment["SWIFTERPM_TEST_NATIVE_SWIFT"] = nativeSwift
        manifestEnvironment["SWIFTERPM_TEST_FETCH_LOG"] = fetchLog.path
        var request = SwifterPMResolutionRequest(
            packageDirectory: package,
            cacheDirectory: package.appendingPathComponent(".build/dependency-cache"),
            disableSandbox: true,
            cachedDirectoryMaterialization: .symlink,
            manifestEnvironment: manifestEnvironment,
            resolutionEnvironment: manifestEnvironment.merging(
                ["GITHUB_TOKEN": "first", "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "first"],
                uniquingKeysWith: { _, new in new }
            ),
            quiet: true
        )
        let initial = try await SwifterPM().resolve(request)
        #expect(try await fileSystem.readTextFile(at: fetchLog.absolutePath) == "credentials available\n")
        let lockfile = package.appendingPathComponent("Package.resolved")
        let originalLockfile = try await fileSystem.readFile(at: lockfile.absolutePath)
        request.forceResolvedVersions = true
        _ = try await SwifterPM().resolve(request)
        let warmEvaluation = try await fileSystem.readFile(at: evaluation.absolutePath)

        request.resolutionEnvironment?["GITHUB_TOKEN"] = "second"
        request.resolutionEnvironment?["ACTIONS_ID_TOKEN_REQUEST_TOKEN"] = "second"
        let warm = try await SwifterPM().resolve(request)
        #expect(warm.pins == initial.pins)
        #expect(try await fileSystem.readFile(at: evaluation.absolutePath) == warmEvaluation)
        #expect(try await fileSystem.readFile(at: lockfile.absolutePath) == originalLockfile)

        try await writeAppPackageManifest(at: package, dependencyURL: dependency.absoluteString, exactVersion: "2.0.0")
        let error = await #expect(throws: ToolError.self) {
            try await SwifterPM().resolve(request)
        }
        #expect(error?.description.contains("out-of-date") == true)
        #expect(try await fileSystem.readFile(at: lockfile.absolutePath) == originalLockfile)
    }

    @Test(.inTemporaryDirectory)
    func warmValidationHonorsCredentialsExplicitlyIncludedInManifestEnvironment() async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        let dependency = root.appendingPathComponent("Dependency")
        try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
        try await initGitDependency(at: dependency, tags: ["1.0.0", "2.0.0"])
        let package = root.appendingPathComponent("App")
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: 6.0
            import Foundation
            import PackageDescription
            let version = ProcessInfo.processInfo.environment["GITHUB_TOKEN"]!
            let package = Package(name: "App", dependencies: [
                .package(url: \(String(reflecting: dependency.absoluteString)), exact: Version(version)!),
            ])
            """,
            to: package.appendingPathComponent("Package.swift")
        )
        var environment = ProcessInfo.processInfo.environment
        environment["GITHUB_TOKEN"] = "1.0.0"
        var request = SwifterPMResolutionRequest(
            packageDirectory: package,
            cacheDirectory: root.appendingPathComponent("cache"),
            disableSandbox: true,
            manifestEnvironment: environment,
            resolutionEnvironment: environment,
            quiet: true
        )
        _ = try await SwifterPM().resolve(request)
        request.forceResolvedVersions = true
        request.manifestEnvironment?["GITHUB_TOKEN"] = "2.0.0"
        let error = await #expect(throws: ToolError.self) {
            try await SwifterPM().resolve(request)
        }
        #expect(error?.description.contains("out-of-date") == true)
    }

    @Test(.inTemporaryDirectory, arguments: [false, true], [false, true])
    func dependencyCacheSupportsRetainedAndFreshWorkspaces(retainWorkspace: Bool, warmCache: Bool) async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        let dependency = root.appendingPathComponent("Dependency")
        try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
        try await initGitDependency(at: dependency, tags: ["1.0.0"])
        let package = root.appendingPathComponent("App")
        try await writeAppPackageManifest(at: package, dependencyURL: dependency.absoluteString)
        let scratch = package.appendingPathComponent(".build")
        var sharedCache = (retainWorkspace ? scratch : root).appendingPathComponent("shared cache")
        var request = SwifterPMResolutionRequest(
            packageDirectory: package,
            cacheDirectory: sharedCache,
            disableSandbox: true,
            cachedDirectoryMaterialization: .symlink,
            quiet: true
        )
        let initial = try await SwifterPM().resolve(request)
        let lockfile = package.appendingPathComponent("Package.resolved")
        let originalLockfile = try await fileSystem.readFile(at: lockfile.absolutePath)

        if !retainWorkspace {
            try await fileSystem.remove(scratch.absolutePath)
        }
        if !warmCache {
            sharedCache = root.appendingPathComponent("cold cache")
            request.cacheDirectory = sharedCache
        }
        request.forceResolvedVersions = true
        let warm = try await SwifterPM().resolve(request)
        #expect(warm.pins == initial.pins)
        #expect(try await fileSystem.readFile(at: lockfile.absolutePath) == originalLockfile)
        #expect(try await fileSystem.exists(sharedCache.appendingPathComponent("manifests/manifest.db").absolutePath))
        #expect(try await fileSystem.exists(scratch.appendingPathComponent("checkouts/dependency/Package.swift").absolutePath))
        let pin = try #require(try await ResolvedFile.read(packageDir: package).pins.first)
        let cache = try await Cache(root: sharedCache)
        #expect(try await fileSystem.exists(cache.sourcePath(pin: pin).appendingPathComponent("Package.swift").absolutePath))
    }

    @Test
    func defaultResolverShellsOutToSwiftPMWithoutWritingWhenRequested() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0"])

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(
                at: package,
                dependencyURL: dependency.path
            )

            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let resolved = try await PackageResolver.resolve(
                packageDir: package,
                scratchDir: root.appendingPathComponent("scratch"),
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                disableSandbox: true,
                writeResolvedFile: false
            )

            let pin = try #require(resolved.pins.first)
            #expect(pin.identity == "dependency")
            #expect(pin.state.version == "1.0.0")
            let packageResolvedExists = try await fileSystem.exists(
                package.appendingPathComponent("Package.resolved").absolutePath
            )
            #expect(!packageResolvedExists)
        }
    }

    @Test
    func localSourceControlPackageLocationRequiresPackageManifest() async throws {
        try await withTemporaryDirectory { root in
            #expect(try await PackageResolver.localSourceControlPackageLocation(root.path) == nil)
            try await fileSystem.atomicWrite(
                "package manifest\n", to: root.appendingPathComponent("Package.swift")
            )

            #expect(
                try await PackageResolver.localSourceControlPackageLocation(root.path)?.path
                    == root.path)
            #expect(
                try await PackageResolver.sourceControlKind(location: root.path)
                    == "localSourceControl")
            #expect(
                try await PackageResolver.sourceControlKind(
                    location: "https://github.com/example/foo")
                    == "remoteSourceControl")
        }
    }

    @Test
    func localSourceControlPackageLocationAcceptsFileURLs() async throws {
        try await withTemporaryDirectory { root in
            try await fileSystem.atomicWrite(
                "package manifest\n", to: root.appendingPathComponent("Package.swift")
            )

            #expect(
                try await PackageResolver.localSourceControlPackageLocation(root.absoluteString)?
                    .path
                    == root.path)
        }
    }

    @Test(.inTemporaryDirectory, arguments: [false, true])
    func forcedInstallWithoutLockfileRequiresOnlyLocalDependencies(unpinnedSourceControl: Bool) async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        let dependency = root.appendingPathComponent("Dependency")
        try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
        let package = root.appendingPathComponent("App")
        if unpinnedSourceControl {
            try await initGitDependency(at: dependency, tags: ["1.0.0"])
            try await writeAppPackageManifest(at: package, dependencyURL: dependency.absoluteString)
        } else {
            try await fileSystem.atomicWrite(
                """
                // swift-tools-version: 6.0
                import PackageDescription
                let package = Package(name: "App", dependencies: [.package(path: "../Dependency")])
                """,
                to: package.appendingPathComponent("Package.swift")
            )
        }
        let request = SwifterPMResolutionRequest(
            packageDirectory: package,
            cacheDirectory: root.appendingPathComponent("cache"),
            disableSandbox: true,
            forceResolvedVersions: true,
            quiet: true
        )
        if unpinnedSourceControl {
            await #expect(throws: ToolError.self) { try await SwifterPM().resolve(request) }
        } else {
            #expect(try await SwifterPM().resolve(request).pins.isEmpty)
        }
        #expect(try await !fileSystem.exists(package.appendingPathComponent("Package.resolved").absolutePath))
    }

    @Test
    func resolveOrLoadReturnsEmptyPinsWhenReadOnlyAndPackageResolvedIsMissing() async throws {
        // A missing Package.resolved under --force-resolved-versions is the
        // normal shape of an all-local package graph: there are no versioned pins
        // to force, and SwiftPM's own `swift package resolve
        // --force-resolved-versions` succeeds as a no-op there and writes no
        // lockfile. resolveOrLoad matches that with an empty pin set rather than
        // erroring. A graph that genuinely needs a lockfile (unpinned remote
        // dependencies) still fails, because `assertResolvedFileUpToDate`
        // delegates the check back to SwiftPM once the checkouts are materialized.
        try await withTemporaryDirectory { root in
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let resolved = try await PackageResolver.resolveOrLoad(
                packageDir: root,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                disableSandbox: true,
                scmToRegistryTransformation: .disabled,
                preferResolvedFile: true,
                readOnly: true,
                skipUpdate: false,
                writeResolvedFile: false,
                progress: nil
            )
            #expect(resolved.pins.isEmpty)
        }
    }

    @Test
    func forceResolvedVersionsRejectsAnOutOfDateLockfileViaSwiftPM() async throws {
        // The readOnly path restores the pins verbatim; out-of-date detection is
        // delegated to `swift package resolve --force-resolved-versions` rather
        // than reimplementing SwiftPM's resolver precomputation. Bumping the
        // manifest past the committed pin must surface SwiftPM's out-of-date
        // error, while an in-sync lockfile must pass.
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0", "2.0.0"])

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(
                at: package, dependencyURL: dependency.path, exactVersion: "1.0.0"
            )

            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let scratch = root.appendingPathComponent("scratch")
            _ = try await PackageResolver.resolve(
                packageDir: package,
                scratchDir: scratch,
                cache: cache,
                registryConfig: RegistryConfig(),
                mirrors: MirrorConfig(),
                disableSandbox: true,
                writeResolvedFile: true
            )

            // In sync: the pinned 1.0.0 satisfies the manifest, so the check passes.
            try await PackageResolver.assertResolvedFileUpToDate(
                packageDir: package,
                scratchDir: scratch,
                cacheDir: cache.root,
                registryConfigurationPath: nil,
                defaultRegistryURL: nil,
                disableSandbox: true,
                scmToRegistryTransformation: .disabled
            )

            // Bump the manifest past the lockfile: SwiftPM rejects the stale pin.
            try await writeAppPackageManifest(
                at: package, dependencyURL: dependency.path, exactVersion: "2.0.0"
            )
            await #expect(throws: ToolError.self) {
                try await PackageResolver.assertResolvedFileUpToDate(
                    packageDir: package,
                    scratchDir: scratch,
                    cacheDir: cache.root,
                    registryConfigurationPath: nil,
                    defaultRegistryURL: nil,
                    disableSandbox: true,
                    scmToRegistryTransformation: .disabled
                )
            }
        }
    }

    /// The restoration path cannot fetch prebuilts, so a warm install into a fresh checkout records swift-syntax's
    /// prebuilts only if SwiftPM runs against the restored workspace. Other graphs keep the restoration path SwiftPM-free.
    @Test(.inTemporaryDirectory, arguments: [("swift-syntax", true), ("Dependency", false)])
    func warmInstallRunsSwiftPMOnlyWhenSwiftSyntaxHasNoRecordedPrebuilts(
        dependencyName: String,
        runsSwiftPM: Bool
    ) async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        let dependency = root.appendingPathComponent(dependencyName)
        try await writeLibraryPackageManifest(at: dependency, name: dependencyName)
        try await initGitDependency(at: dependency, tags: ["1.0.0"])
        let cache = root.appendingPathComponent("cache")
        let first = root.appendingPathComponent("first/App")
        let second = root.appendingPathComponent("second/App")
        for package in [first, second] {
            try await writeAppPackageManifest(at: package, dependencyURL: dependency.path, dependencyName: dependencyName)
        }
        _ = try await SwifterPM().resolve(SwifterPMResolutionRequest(
            packageDirectory: first, cacheDirectory: cache, disableSandbox: true, quiet: true
        ))
        let resolved = try await fileSystem.readTextFile(at: first.appendingPathComponent("Package.resolved").absolutePath)
        try await fileSystem.atomicWrite(resolved, to: second.appendingPathComponent("Package.resolved"))

        let messages = Mutex([String]())
        try await SwifterPM.withDebugHandler({ message in messages.withLock { $0.append(message) } }) {
            _ = try await SwifterPM().resolve(SwifterPMResolutionRequest(
                packageDirectory: second, cacheDirectory: cache, disableSandbox: true, quiet: true
            ))
        }

        let phases = messages.withLock { $0 }
        #expect(phases.contains { $0.hasPrefix("writing workspace state took") })
        #expect(phases.contains { $0.hasPrefix("validating Package.resolved with SwiftPM took") } == runsSwiftPM)
    }

    /// Recording missing prebuilts runs SwiftPM, whose `NativeWorkspace.prepare` privatizes
    /// symlinked checkouts into copies so SwiftPM never mutates the shared cache. Once SwiftPM
    /// finishes, a symlink-mode warm install must re-link every restored checkout (not just
    /// `swift-syntax`) back to the cache, while copy/CI mode must leave copies as copies.
    @Test(.inTemporaryDirectory, arguments: [false, true])
    func warmInstallRelinksCheckoutsAfterRecordingPrebuilts(copyCheckouts: Bool) async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        let swiftSyntax = root.appendingPathComponent("swift-syntax")
        let other = root.appendingPathComponent("Dependency")
        for (directory, name) in [(swiftSyntax, "swift-syntax"), (other, "Dependency")] {
            try await writeLibraryPackageManifest(at: directory, name: name)
            try await initGitDependency(at: directory, tags: ["1.0.0"])
        }
        let cache = root.appendingPathComponent("cache")
        let first = root.appendingPathComponent("first/App")
        let second = root.appendingPathComponent("second/App")
        let manifest = """
        // swift-tools-version: 5.9
        import PackageDescription
        let package = Package(
            name: "App",
            dependencies: [
                .package(url: "\(swiftSyntax.path)", exact: "1.0.0"),
                .package(url: "\(other.path)", exact: "1.0.0"),
            ],
            targets: [
                .target(name: "App", dependencies: [
                    .product(name: "swift-syntax", package: "swift-syntax"),
                    .product(name: "Dependency", package: "Dependency"),
                ]),
            ]
        )
        """
        for package in [first, second] {
            try await fileSystem.atomicWrite(manifest, to: package.appendingPathComponent("Package.swift"))
            try await fileSystem.atomicWrite(
                "public let app = 1\n", to: package.appendingPathComponent("Sources/App/App.swift")
            )
        }
        _ = try await SwifterPM().resolve(SwifterPMResolutionRequest(
            packageDirectory: first, cacheDirectory: cache, disableSandbox: true, quiet: true
        ))
        let resolved = try await fileSystem.readTextFile(at: first.appendingPathComponent("Package.resolved").absolutePath)
        try await fileSystem.atomicWrite(resolved, to: second.appendingPathComponent("Package.resolved"))
        var environment = ProcessInfo.processInfo.environment
        for key in ["CI", "GITHUB_RUN_ID", "BUILD_NUMBER"] { environment.removeValue(forKey: key) }
        if copyCheckouts { environment["CI"] = "1" }
        let messages = Mutex([String]())
        try await Environment.$values.withValue(environment) {
            try await SwifterPM.withDebugHandler({ message in messages.withLock { $0.append(message) } }) {
                _ = try await SwifterPM().resolve(SwifterPMResolutionRequest(
                    packageDirectory: second, cacheDirectory: cache, disableSandbox: true,
                    cachedDirectoryMaterialization: .automatic, quiet: true
                ))
            }
        }
        #expect(messages.withLock { $0 }.contains { $0.hasPrefix("validating Package.resolved with SwiftPM took") })
        let checkouts = second.appendingPathComponent(".build/checkouts")
        let resolvedCache = cache.resolvingSymlinksInPath()
        for name in ["swift-syntax", "Dependency"] {
            let checkout = checkouts.appendingPathComponent(name)
            #expect(try await fileSystem.exists(checkout.appendingPathComponent("Package.swift").absolutePath))
            if copyCheckouts {
                #expect(fileSystem.isDirectoryAndNotSymlink(checkout))
            } else {
                #expect(fileSystem.isSymlink(checkout))
                #expect(checkout.resolvingSymlinksInPath().isDescendant(of: resolvedCache))
            }
        }
    }

    enum PreparedCheckout: CaseIterable {
        /// A Git-free copy SwiftPM can use as is.
        case privateCopy
        /// A link into a Git-free shared cache entry, which `NativeWorkspace.prepare` privatizes.
        case cachedSourceLink
        /// A link into a legacy shared Git cache entry, which SwiftPM must fetch again.
        case legacyGitLink
    }

    /// Recording prebuilts is an optimization, so a failed SwiftPM run only warns. Preparing the workspace for it detaches
    /// links into the shared cache (privatizing Git-free snapshots and removing legacy Git links), so when it fails, the
    /// install links them again rather than leaving copies or missing checkouts behind.
    @Test(.inTemporaryDirectory, arguments: PreparedCheckout.allCases)
    func failedPrebuiltRecordingWarnsAndKeepsRestoredCheckouts(_ checkout: PreparedCheckout) async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        let (package, scratch) = try await packageWhoseSwiftPMValidationFails(root: root)
        let checkouts = scratch.appendingPathComponent("checkouts")
        let expectedLinkTarget: URL?
        switch checkout {
        case .privateCopy:
            try await writeLibraryPackageManifest(at: checkouts.appendingPathComponent("swift-syntax"), name: "SwiftSyntax")
            expectedLinkTarget = nil
        case .cachedSourceLink:
            let cached = root.appendingPathComponent("shared-cache/swift-syntax")
            try await writeLibraryPackageManifest(at: cached, name: "SwiftSyntax")
            try await fileSystem.makeDirectory(at: checkouts.absolutePath, options: [.createTargetParentDirectories])
            try await fileSystem.createSymbolicLink(
                from: checkouts.appendingPathComponent("swift-syntax").absolutePath, to: cached.absolutePath
            )
            expectedLinkTarget = cached
        case .legacyGitLink:
            let legacy = root.appendingPathComponent("legacy-cache/swift-syntax")
            try await writeLibraryPackageManifest(at: legacy, name: "SwiftSyntax")
            try await initGitDependency(at: legacy, tags: ["1.0.0"])
            try await fileSystem.makeDirectory(at: checkouts.absolutePath, options: [.createTargetParentDirectories])
            try await fileSystem.createSymbolicLink(
                from: checkouts.appendingPathComponent("swift-syntax").absolutePath, to: legacy.absolutePath
            )
            expectedLinkTarget = legacy
        }
        let warnings = Mutex([String]())

        try await Environment.$warningHandler.withValue({ message in warnings.withLock { $0.append(message) } }) {
            try await recordMissingPrebuilts(package: package, scratch: scratch, cache: root.appendingPathComponent("cache"))
        }

        #expect(warnings.withLock { $0 }.contains { $0.contains("could not record SwiftPM's prebuilts") })
        let swiftSyntax = checkouts.appendingPathComponent("swift-syntax")
        #expect(try await fileSystem.exists(swiftSyntax.appendingPathComponent("Package.swift").absolutePath))
        if let expectedLinkTarget {
            #expect(fileSystem.isSymlink(swiftSyntax))
            #expect(
                swiftSyntax.resolvingSymlinksInPath().path
                    == expectedLinkTarget.resolvingSymlinksInPath().path
            )
        } else {
            #expect(fileSystem.isDirectoryAndNotSymlink(swiftSyntax))
        }
    }

    /// SwiftPM records prebuilts while it resolves, before the forced-lockfile check can fail, for example on a lockfile
    /// another Xcode wrote. Then swift-syntax uses the prebuilt, so warning that it builds from source would be wrong.
    @Test(.inTemporaryDirectory, arguments: [true, false])
    func failedPrebuiltRecordingWarnsOnlyWhenSwiftPMRecordedNoPrebuilts(swiftPMRecordsPrebuilts: Bool) async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        let (package, scratch) = try await packageWhoseSwiftPMValidationFails(root: root)
        try await writeLibraryPackageManifest(
            at: scratch.appendingPathComponent("checkouts/swift-syntax"), name: "SwiftSyntax"
        )
        let recordedState = root.appendingPathComponent("recorded")
        try await writeWorkspaceState(
            prebuilts: swiftPMRecordsPrebuilts
                ? [swiftSyntaxPrebuilt(scratchDir: scratch, version: "1.0.0", name: "swiftlang-6.4.0.34.1-macosx27.2")] : [],
            scratchDir: recordedState
        )
        let bin = root.appendingPathComponent("bin")
        try await fileSystem.atomicWrite(
            #"""
            #!/bin/sh
            case " $* " in
              *" resolve "*)
                cp "$SWIFTERPM_TEST_RECORDED_STATE" "$SWIFTERPM_TEST_SCRATCH/workspace-state.json"
                echo "error: an out-of-date resolved file was detected" >&2
                exit 1
                ;;
            esac
            exec "$SWIFTERPM_TEST_NATIVE_SWIFT" "$@"
            """#,
            to: bin.appendingPathComponent("swift")
        )
        try await SystemProcess.run("/bin/chmod", ["+x", bin.appendingPathComponent("swift").path])
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "\(bin.path):\(environment["PATH"] ?? "/usr/bin:/bin")"
        environment["SWIFTERPM_TEST_NATIVE_SWIFT"] = try await SystemProcess.output("/usr/bin/which", ["swift"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        environment["SWIFTERPM_TEST_RECORDED_STATE"] = recordedState.appendingPathComponent("workspace-state.json").path
        environment["SWIFTERPM_TEST_SCRATCH"] = scratch.path
        let warnings = Mutex([String]())

        try await Environment.$manifestValues.withValue(environment) {
            try await Environment.$warningHandler.withValue({ message in warnings.withLock { $0.append(message) } }) {
                try await recordMissingPrebuilts(package: package, scratch: scratch, cache: root.appendingPathComponent("cache"))
            }
        }

        #expect(try await recordedPrebuiltPaths(scratchDir: scratch).count == (swiftPMRecordsPrebuilts ? 1 : 0))
        #expect(warnings.withLock { $0 }.contains { $0.contains("builds from source") } == !swiftPMRecordsPrebuilts)
    }

    @Test(.inTemporaryDirectory)
    func cancelledPrebuiltRecordingThrowsInsteadOfWarning() async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        let (package, scratch) = try await packageWhoseSwiftPMValidationFails(root: root)
        try await writeLibraryPackageManifest(
            at: scratch.appendingPathComponent("checkouts/swift-syntax"), name: "SwiftSyntax"
        )
        let warnings = Mutex([String]())

        let recording = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await Environment.$warningHandler.withValue({ message in warnings.withLock { $0.append(message) } }) {
                try await recordMissingPrebuilts(package: package, scratch: scratch, cache: root.appendingPathComponent("cache"))
            }
        }

        await #expect(throws: CancellationError.self) { try await recording.value }
        #expect(warnings.withLock { $0 }.isEmpty)
    }

    /// A package pinning swift-syntax without recorded prebuilts, so recording them runs SwiftPM, whose manifest SwiftPM
    /// fails to load.
    private func packageWhoseSwiftPMValidationFails(root: URL) async throws -> (package: URL, scratch: URL) {
        let package = root.appendingPathComponent("App")
        try await fileSystem.makeDirectory(at: package.absolutePath, options: [.createTargetParentDirectories])
        try await fileSystem.atomicWrite(
            "// swift-tools-version:5.9\nthis is not a manifest\n", to: package.appendingPathComponent("Package.swift")
        )
        return (package, package.appendingPathComponent(".build"))
    }

    private func recordMissingPrebuilts(package: URL, scratch: URL, cache: URL) async throws {
        try await PackageResolver.recordMissingPrebuilts(
            resolved: ResolvedPins(originHash: nil, pins: [swiftSyntaxPin(version: "1.0.0")], version: 3),
            packageDir: package,
            scratchDir: scratch,
            cacheDir: cache,
            registryConfigurationPath: nil,
            defaultRegistryURL: nil,
            disableSandbox: true,
            scmToRegistryTransformation: .disabled
        )
    }

    @Test(.inTemporaryDirectory)
    func forcedValidationIsReusedAcrossCheckoutsOfTheSameInputs() async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        let dependency = root.appendingPathComponent("Dependency")
        try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
        try await initGitDependency(at: dependency, tags: ["1.0.0", "2.0.0"])
        let cache = root.appendingPathComponent("cache")
        let first = root.appendingPathComponent("first/App")
        let second = root.appendingPathComponent("second/App")
        try await writeAppPackageManifest(at: first, dependencyURL: dependency.path, exactVersion: "1.0.0")
        _ = try await SwifterPM().resolve(SwifterPMResolutionRequest(
            packageDirectory: first, cacheDirectory: cache, disableSandbox: true, quiet: true
        ))
        try await writeAppPackageManifest(at: second, dependencyURL: dependency.path, exactVersion: "1.0.0")
        let resolved = try await fileSystem.readTextFile(at: first.appendingPathComponent("Package.resolved").absolutePath)
        try await fileSystem.atomicWrite(resolved, to: second.appendingPathComponent("Package.resolved"))

        let messages = Mutex([String]())
        func install(_ package: URL) async throws {
            try await SwifterPM.withDebugHandler({ message in messages.withLock { $0.append(message) } }) {
                _ = try await SwifterPM().resolve(SwifterPMResolutionRequest(
                    packageDirectory: package, cacheDirectory: cache, disableSandbox: true,
                    forceResolvedVersions: true, quiet: true
                ))
            }
        }
        func validations() -> [String] {
            messages.withLock { messages in
                defer { messages.removeAll() }
                return messages.compactMap {
                    if $0.hasPrefix("validating Package.resolved with SwiftPM took") { return "validated" }
                    return $0.hasSuffix("skipping it") ? "skipped" : nil
                }
            }
        }

        try await install(first)
        #expect(validations() == ["validated"])
        try await install(first)
        #expect(validations() == ["skipped"])
        try await install(second)
        #expect(validations() == ["skipped"])

        // A lockfile edited to a pin the manifest rejects keeps its origin hash, but it is a
        // new input, so SwiftPM validates it again and rejects it.
        let revision = { (tag: String) async throws -> String in
            try await String(
                decoding: SystemProcess.run("git", ["rev-parse", "\(tag)^{commit}"], workingDirectory: dependency).stdout,
                as: UTF8.self
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let edited = try await resolved
            .replacingOccurrences(of: revision("1.0.0"), with: revision("2.0.0"))
            .replacingOccurrences(of: "\"1.0.0\"", with: "\"2.0.0\"")
        try await fileSystem.atomicWrite(edited, to: second.appendingPathComponent("Package.resolved"))
        await #expect(throws: ToolError.self) { try await install(second) }
        #expect(!validations().contains("skipped"))
    }

    @Test(.inTemporaryDirectory)
    func forcedValidationKeyIgnoresTheCheckoutLocationButNotItsInputs() async throws {
        let root = try #require(FileSystem.temporaryTestDirectory).fileURL
        func key(_ worktree: String) async -> String? {
            let package = root.appendingPathComponent("\(worktree)/App")
            return await ResolvedFileValidation.key(
                packageDir: package, scratchDir: package.appendingPathComponent(".build"),
                registryConfigurationPath: nil, defaultRegistryURL: nil, disableSandbox: true,
                scmToRegistryTransformation: .disabled
            )
        }
        for worktree in ["first", "second"] {
            let package = root.appendingPathComponent("\(worktree)/App")
            try await writeMinimalPackageManifest(at: root.appendingPathComponent("\(worktree)/Local"), name: "Local")
            try await fileSystem.makeDirectory(at: package.absolutePath, options: [.createTargetParentDirectories])
            try await fileSystem.atomicWrite(
                """
                // swift-tools-version: 6.0
                import PackageDescription
                let package = Package(name: "App", dependencies: [.package(path: "../Local")])
                """,
                to: package.appendingPathComponent("Package.swift")
            )
            try await fileSystem.atomicWrite(#"{"pins":[],"version":3}"#, to: package.appendingPathComponent("Package.resolved"))
        }
        let first = try #require(await key("first"))
        #expect(await key("second") == first)

        try await fileSystem.atomicWrite(
            #"{"object":{"prebuilts":[{"identity":"swift-syntax","version":"602.0.0","libraryName":"MacroSupport","path":"/prebuilts/MacroSupport"}]},"version":7}"#,
            to: root.appendingPathComponent("second/App/.build/workspace-state.json")
        )
        let withPrebuilts = await key("second")
        #expect(withPrebuilts != first)

        try await writeMinimalPackageManifest(at: root.appendingPathComponent("second/Local"), name: "Renamed")
        #expect(await key("second") != withPrebuilts)
    }

    @Test
    func coldResolutionSeedsTheSwifterPMSourceCache() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0"])

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(at: package, dependencyURL: dependency.path)
            let cacheDirectory = root.appendingPathComponent("cache")
            let cache = try await Cache(root: cacheDirectory)

            let result = try await SwifterPM().resolve(
                .init(
                    packageDirectory: package,
                    cacheDirectory: cacheDirectory,
                    scratchDirectory: root.appendingPathComponent("scratch"),
                    disableSandbox: true,
                    quiet: true
                ))

            #expect(result.pins.map(\.identity) == ["dependency"])
            #expect(try await cache.hasCachedSources())
            #expect(
                try await !PackageResolver.shouldUseNativeColdPath(
                    packageDir: package,
                    cacheRoot: cache.root,
                    registryConfig: RegistryConfig()
                )
            )

            let pin = try #require(
                try await ResolvedFile.read(packageDir: package).pins.first
            )
            let cachedSource = try cache.sourcePath(pin: pin)
            try await fileSystem.atomicWrite(
                "cached\n",
                to: cachedSource.appendingPathComponent(".swifterpm-cache-marker")
            )

            let freshScratch = root.appendingPathComponent("fresh-scratch")
            let warmResult = try await SwifterPM().resolve(
                .init(
                    packageDirectory: package,
                    cacheDirectory: cacheDirectory,
                    scratchDirectory: freshScratch,
                    disableSandbox: true,
                    quiet: true
                ))

            #expect(warmResult.pins.map(\.identity) == ["dependency"])
            #expect(
                try await fileSystem.exists(
                    freshScratch
                        .appendingPathComponent("checkouts")
                        .appendingPathComponent(PinKind.checkoutDirectoryName(pin, mirrors: MirrorConfig()))
                        .appendingPathComponent(".swifterpm-cache-marker")
                        .absolutePath
                )
            )
        }
    }

    @Test
    func coldResolutionWritesThePackageInfoCacheForTheResolvedPins() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0"])

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(at: package, dependencyURL: dependency.path)
            let cacheDirectory = root.appendingPathComponent("cache")
            let scratch = root.appendingPathComponent("scratch")
            #expect(
                try await PackageResolver.shouldUseNativeColdPath(
                    packageDir: package,
                    cacheRoot: cacheDirectory,
                    registryConfig: RegistryConfig()
                )
            )

            _ = try await SwifterPM().resolve(
                .init(
                    packageDirectory: package,
                    cacheDirectory: cacheDirectory,
                    scratchDirectory: scratch,
                    disableSandbox: true,
                    quiet: true
                ))

            let pin = try #require(
                try await ResolvedFile.read(packageDir: package).pins.first
            )
            let indexPath = scratch.appendingPathComponent("swifterpm/package-info/index.json")
            let index = try #require(
                JSONSerialization.jsonObject(
                    with: try await fileSystem.readFile(at: indexPath.absolutePath))
                    as? [String: Any])
            let entries = try #require(index["packages"] as? [[String: Any]])
            #expect(entries.map { $0["identity"] as? String } == ["dependency"])
            let entry = try #require(entries.first)
            #expect(entry["revision"] as? String == pin.state.revision)
            #expect(entry["version"] as? String == "1.0.0")
            let packageInfoPath = try #require(entry["package_info_path"] as? String)
            #expect(try await fileSystem.exists(URL(fileURLWithPath: packageInfoPath).absolutePath))
        }
    }

    @Test
    func coldResolutionWritesTheOriginHashForPackagesBelowToolsVersion510() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0", "1.1.0"])

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(at: package, dependencyURL: dependency.path, toolsVersion: "5.9")
            func resolveCold(_ name: String) async throws -> ResolvedPins {
                let cacheDirectory = root.appendingPathComponent("\(name)-cache")
                #expect(
                    try await PackageResolver.shouldUseNativeColdPath(
                        packageDir: package,
                        cacheRoot: cacheDirectory,
                        registryConfig: RegistryConfig()
                    )
                )
                _ = try await SwifterPM().resolve(
                    .init(
                        packageDirectory: package,
                        cacheDirectory: cacheDirectory,
                        scratchDirectory: root.appendingPathComponent("\(name)-scratch"),
                        disableSandbox: true,
                        quiet: true
                    ))
                return try await ResolvedFile.read(packageDir: package)
            }

            let cold = try await resolveCold("cold")
            #expect(cold.version == 2)
            #expect(cold.pins.map(\.state.version) == ["1.0.0"])
            #expect(cold.originHash == (try await ResolvedFile.packageOriginHash(packageDir: package)))

            // SwiftPM leaves Package.resolved alone when its pins are unchanged.
            var withoutOriginHash = cold
            withoutOriginHash.originHash = nil
            try await ResolvedFile.write(packageDir: package, resolved: withoutOriginHash, mirrors: MirrorConfig())
            let unchanged = try await resolveCold("unchanged")
            #expect(unchanged.pins == cold.pins)
            #expect(unchanged.originHash == (try await ResolvedFile.packageOriginHash(packageDir: package)))

            try await writeAppPackageManifest(
                at: package, dependencyURL: dependency.path, exactVersion: "1.1.0", toolsVersion: "5.9"
            )
            let bumped = try await resolveCold("bumped")
            #expect(bumped.version == 2)
            #expect(bumped.pins.map(\.state.version) == ["1.1.0"])
            #expect(bumped.originHash == (try await ResolvedFile.packageOriginHash(packageDir: package)))
            #expect(try await ResolvedFile.readIfCurrent(packageDir: package) != nil)
        }
    }

    @Test
    func coldForcedResolutionLeavesTheResolvedFileWithoutAnOriginHashUntouched() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0"])

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(at: package, dependencyURL: dependency.path, toolsVersion: "5.9")
            _ = try await SwifterPM().resolve(
                .init(
                    packageDirectory: package,
                    cacheDirectory: root.appendingPathComponent("cache"),
                    scratchDirectory: root.appendingPathComponent("scratch"),
                    disableSandbox: true,
                    quiet: true
                ))
            var withoutOriginHash = try await ResolvedFile.read(packageDir: package)
            withoutOriginHash.originHash = nil
            try await ResolvedFile.write(packageDir: package, resolved: withoutOriginHash, mirrors: MirrorConfig())
            let lockfile = package.appendingPathComponent("Package.resolved")
            let original = try await fileSystem.readFile(at: lockfile.absolutePath)

            _ = try await SwifterPM().resolve(
                .init(
                    packageDirectory: package,
                    cacheDirectory: root.appendingPathComponent("forced-cache"),
                    scratchDirectory: root.appendingPathComponent("forced-scratch"),
                    disableSandbox: true,
                    forceResolvedVersions: true,
                    restorePackage: false,
                    quiet: true
                ))

            #expect(try await fileSystem.readFile(at: lockfile.absolutePath) == original)
        }
    }

    @Test
    func coldResolutionCopiesCheckoutsInContinuousIntegration() async throws {
        try await Environment.$values.withValue(["CI": "1"]) {
            try await withTemporaryDirectory { root in
                let dependency = root.appendingPathComponent("Dependency")
                try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
                try await initGitDependency(at: dependency, tags: ["1.0.0"])

                let package = root.appendingPathComponent("App")
                try await writeAppPackageManifest(at: package, dependencyURL: dependency.path)
                let cacheDirectory = root.appendingPathComponent("cache")
                let scratch = root.appendingPathComponent("scratch")

                let result = try await SwifterPM().resolve(
                    .init(
                        packageDirectory: package,
                        cacheDirectory: cacheDirectory,
                        scratchDirectory: scratch,
                        disableSandbox: true,
                        quiet: true
                    ))

                #expect(result.pins.map(\.identity) == ["dependency"])
                let pin = try #require(
                    try await ResolvedFile.read(packageDir: package).pins.first
                )
                let checkout = scratch
                    .appendingPathComponent("checkouts")
                    .appendingPathComponent(PinKind.checkoutDirectoryName(pin, mirrors: MirrorConfig()))
                #expect(fileSystem.isDirectoryAndNotSymlink(checkout))
                #expect(try await fileSystem.exists(checkout.appendingPathComponent("Package.swift").absolutePath))

                try await fileSystem.remove(cacheDirectory.absolutePath)
                #expect(try await fileSystem.exists(checkout.appendingPathComponent("Package.swift").absolutePath))
            }
        }
    }

    @Test
    func coldResolutionRepairsDanglingCheckoutsInContinuousIntegration() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0"])

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(at: package, dependencyURL: dependency.path)
            let cacheDirectory = root.appendingPathComponent("cache")
            let scratch = root.appendingPathComponent("scratch")

            try await Environment.withCachedDirectoryMaterialization(.symlink) {
                _ = try await SwifterPM().resolve(
                    .init(
                        packageDirectory: package,
                        cacheDirectory: cacheDirectory,
                        scratchDirectory: scratch,
                        disableSandbox: true,
                        quiet: true
                    ))
            }

            let pin = try #require(
                try await ResolvedFile.read(packageDir: package).pins.first
            )
            let checkout = scratch
                .appendingPathComponent("checkouts")
                .appendingPathComponent(PinKind.checkoutDirectoryName(pin, mirrors: MirrorConfig()))
            let cache = try await Cache(root: cacheDirectory)
            try await fileSystem.remove((try cache.sourcePath(pin: pin)).absolutePath)

            try await Environment.$values.withValue(["CI": "1"]) {
                _ = try await SwifterPM().resolve(
                    .init(
                        packageDirectory: package,
                        cacheDirectory: cacheDirectory,
                        scratchDirectory: scratch,
                        disableSandbox: true,
                        quiet: true
                    ))
            }

            #expect(fileSystem.isDirectoryAndNotSymlink(checkout))
            #expect(try await fileSystem.exists(checkout.appendingPathComponent("Package.swift").absolutePath))
        }
    }

    @Test
    func updateReresolvesFreshEvenWhenTheWorkspaceStatePinsAnOldVersion() async throws {
        // swifterpm implements update as "delete Package.resolved, run
        // `swift package resolve`", but SwiftPM's `resolve` falls back to the
        // pins recorded in `.build/workspace-state.json` when Package.resolved
        // is missing. Leaving that file in place silently pinned the resolve
        // at whatever the previous install had checked out — so `tuist install
        // -u` never actually updated the graph. Update has to clear both.
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0"])

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(
                at: package,
                dependencyURL: dependency.path,
                exactVersion: "1.0.0"
            )

            let cacheDirectory = root.appendingPathComponent("cache")
            let scratch = root.appendingPathComponent("scratch")

            let initial = try await SwifterPM().resolve(
                .init(
                    packageDirectory: package,
                    cacheDirectory: cacheDirectory,
                    scratchDirectory: scratch,
                    disableSandbox: true,
                    quiet: true
                )
            )
            try #require(initial.pins.first?.version == "1.0.0", "expected initial pin at 1.0.0")

            // Publish a newer version at its own commit and widen the manifest
            // so both 1.0.0 and 1.5.0 satisfy it. Update has to pick 1.5.0.
            try await addCommitAndTag(at: dependency, tag: "1.5.0")
            try await writeAppPackageManifest(
                at: package,
                dependencyURL: dependency.path,
                fromVersion: "1.0.0"
            )

            let updated = try await SwifterPM().update(
                .init(
                    packageDirectory: package,
                    cacheDirectory: cacheDirectory,
                    scratchDirectory: scratch,
                    disableSandbox: true,
                    quiet: true
                )
            )
            #expect(updated.pins.first?.version == "1.5.0")
        }
    }

    @Test
    func resolvingBackToAnOlderVersionRestoresThatVersionsOwnBinaryArtifact() async throws {
        // `.build/checkouts/<identity>` is a whole-directory symlink into our own
        // persistent, per-revision source cache (`WorkspaceRestorer.restoreSourcePins`).
        // Bumping the pin to a new revision runs native `swift package resolve`, which
        // doesn't know that directory is shared: it treats the existing checkout as its
        // own disposable working copy and updates it with an in-place `git checkout`
        // through the symlink, silently overwriting the OLD revision's cache slot with
        // the NEW revision's tree. That slot's freshness marker isn't part of the
        // git-tracked content, so it keeps claiming the old revision. Resolving back to
        // that revision later then reused the poisoned slot as-is: the binary artifact
        // restored (and ultimately vended into the generated project) silently stayed
        // the newer version's, with no checksum mismatch and no error. Reported as
        // https://github.com/tuist/tuist/issues/13457 via an Intercom SDK downgrade.
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeBinaryDependencyPackageManifest(at: dependency, marker: "v1")
            try await initGitBinaryDependency(at: dependency, tags: ["1.0.0"])

            let package = root.appendingPathComponent("App")
            try await writeBinaryAppPackageManifest(
                at: package,
                dependencyURL: dependency.path,
                exactVersion: "1.0.0"
            )

            let cacheDirectory = root.appendingPathComponent("cache")
            let scratch = root.appendingPathComponent("scratch")
            let request = SwifterPMResolutionRequest(
                packageDirectory: package,
                cacheDirectory: cacheDirectory,
                scratchDirectory: scratch,
                disableSandbox: true,
                quiet: true
            )

            _ = try await SwifterPM().resolve(request)
            #expect(
                try await restoredBinaryArtifactMarker(scratch: scratch, identity: "dependency") == "v1"
            )

            try await addCommitAndTagWithBinaryArtifact(at: dependency, tag: "2.0.0", marker: "v2")
            try await writeBinaryAppPackageManifest(
                at: package,
                dependencyURL: dependency.path,
                exactVersion: "2.0.0"
            )
            let bumped = try await SwifterPM().resolve(request)
            #expect(bumped.pins.first?.version == "2.0.0")
            #expect(
                try await restoredBinaryArtifactMarker(scratch: scratch, identity: "dependency") == "v2"
            )

            try await writeBinaryAppPackageManifest(
                at: package,
                dependencyURL: dependency.path,
                exactVersion: "1.0.0"
            )
            let reverted = try await SwifterPM().resolve(request)
            #expect(reverted.pins.first?.version == "1.0.0")
            #expect(
                try await restoredBinaryArtifactMarker(scratch: scratch, identity: "dependency") == "v1"
            )
        }
    }

    @Test
    func aMirroredSourceControlDependencyResolvesAndRestoresThroughTheMirror() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0"])
            let mirror = root.appendingPathComponent("mirror/Mirrored.git")
            try await SystemProcess.run("git", ["clone", "-q", "--bare", dependency.path, mirror.path])
            // A GitHub location, which SwifterPM rewrites into its canonical form (without `.git`)
            // when it loads Package.resolved; the mirror still has to apply to it.
            let original = "https://github.com/swifterpm-fixtures/dependency.git"
            let mirrorURL = "file://\(mirror.path)"

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(at: package, dependencyURL: original)
            try await writeMirrorsConfiguration(
                [original: mirrorURL], to: package.appendingPathComponent(".swiftpm/configuration/mirrors.json")
            )
            let cacheDirectory = root.appendingPathComponent("cache")

            let cold = try await resolveIgnoringAmbientMirrorConfig(
                package: package, cache: cacheDirectory, scratch: root.appendingPathComponent("cold")
            )

            // SwiftPM names the pin after the mirror but records the original location.
            #expect(cold.pins.map(\.identity) == ["mirrored"])
            #expect(cold.pins.map(\.location) == [original])
            #expect(
                try await !PackageResolver.shouldUseNativeColdPath(
                    packageDir: package, cacheRoot: cacheDirectory, registryConfig: RegistryConfig()
                )
            )

            let warmScratch = root.appendingPathComponent("warm")
            let warm = try await resolveIgnoringAmbientMirrorConfig(
                package: package, cache: cacheDirectory, scratch: warmScratch
            )

            #expect(warm.pins.map(\.identity) == ["mirrored"])
            // SwiftPM only maps a pin whose location matches the mirror's original exactly.
            #expect(try await ResolvedFile.read(packageDir: package).pins.map(\.location) == [original])
            #expect(
                try await fileSystem.exists(
                    warmScratch.appendingPathComponent("checkouts/Mirrored/Package.swift").absolutePath
                )
            )
            let dependencyState = try #require(try await workspaceStateDependencies(scratch: warmScratch).first)
            let packageRef = try #require(dependencyState["packageRef"] as? [String: Any])
            #expect(packageRef["identity"] as? String == "mirrored")
            #expect(packageRef["location"] as? String == mirrorURL)
            #expect(dependencyState["subpath"] as? String == "Mirrored")
        }
    }

    @Test
    func restoringAMirroredSourceControlPinFetchesItFromTheMirror() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0"])
            let mirror = root.appendingPathComponent("mirror/dependency.git")
            try await SystemProcess.run("git", ["clone", "-q", "--bare", dependency.path, mirror.path])
            let revision = try await SystemProcess.output(
                "git", ["rev-parse", "HEAD"], workingDirectory: dependency
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            let original = "https://git.invalid/acme/dependency.git"

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(at: package, dependencyURL: original)
            try await writeMirrorsConfiguration(
                [original: "file://\(mirror.path)"],
                to: package.appendingPathComponent(".swiftpm/configuration/mirrors.json")
            )
            try await ResolvedFile.write(
                packageDir: package,
                resolved: ResolvedPins(
                    originHash: nil,
                    pins: [
                        ResolvedPin(
                            identity: "dependency",
                            kind: "remoteSourceControl",
                            location: original,
                            state: ResolvedState(branch: nil, revision: revision, version: "1.0.0")
                        ),
                    ],
                    version: 3
                ),
                mirrors: MirrorConfig()
            )
            let scratch = root.appendingPathComponent("scratch")

            try await withoutAmbientMirrorConfig {
                try await SwifterPM().restore(
                    SwifterPMRestoreRequest(
                        packageDirectory: package,
                        cacheDirectory: root.appendingPathComponent("cache"),
                        scratchDirectory: scratch,
                        disableSandbox: true,
                        disablePackageInfoCache: true,
                        quiet: true
                    )
                )
            }

            #expect(
                try await fileSystem.exists(
                    scratch.appendingPathComponent("checkouts/dependency/Package.swift").absolutePath
                )
            )
            let resolved = try await ResolvedFile.read(packageDir: package)
            #expect(resolved.pins.map(\.location) == [original])
        }
    }

    @Test(arguments: [false, true])
    func aPinTheMirrorRenamesIsResolvedAgain(skipUpdate: Bool) async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0"])
            let mirror = root.appendingPathComponent("mirror/Mirrored.git")
            try await SystemProcess.run("git", ["clone", "-q", "--bare", dependency.path, mirror.path])
            let original = "https://git.invalid/acme/dependency.git"

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(at: package, dependencyURL: original)
            try await writeMirrorsConfiguration(
                [original: "file://\(mirror.path)"],
                to: package.appendingPathComponent(".swiftpm/configuration/mirrors.json")
            )
            let cacheDirectory = root.appendingPathComponent("cache")
            _ = try await resolveIgnoringAmbientMirrorConfig(
                package: package, cache: cacheDirectory, scratch: root.appendingPathComponent("cold")
            )
            // The lockfile as it reads when committed from a machine without the mirror, with the
            // cache holding that pin too so the resolution takes the warm path.
            var resolved = try await ResolvedFile.read(packageDir: package)
            let cache = try await Cache(root: cacheDirectory)
            let minted = try cache.sourcePath(pin: resolved.pins[0])
            resolved.pins[0].identity = "dependency"
            let renamed = try cache.sourcePath(pin: resolved.pins[0])
            try await fileSystem.makeDirectory(
                at: renamed.deletingLastPathComponent().absolutePath, options: [.createTargetParentDirectories]
            )
            try await fileSystem.copy(minted.absolutePath, to: renamed.absolutePath)
            try await ResolvedFile.write(packageDir: package, resolved: resolved, mirrors: MirrorConfig())
            #expect(
                try await !PackageResolver.shouldUseNativeColdPath(
                    packageDir: package, cacheRoot: cacheDirectory, registryConfig: RegistryConfig()
                )
            )

            let result = try await resolveIgnoringAmbientMirrorConfig(
                package: package,
                cache: cacheDirectory,
                scratch: root.appendingPathComponent("warm"),
                skipUpdate: skipUpdate
            )

            #expect(result.pins.map(\.identity) == ["mirrored"])
            #expect(try await ResolvedFile.read(packageDir: package).pins.map(\.identity) == ["mirrored"])
        }
    }

    @Test
    func removingARenamingMirrorResolvesThePinAgain() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0"])
            let mirror = root.appendingPathComponent("mirror/Mirrored.git")
            try await SystemProcess.run("git", ["clone", "-q", "--bare", dependency.path, mirror.path])

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(at: package, dependencyURL: dependency.path)
            let mirrors = package.appendingPathComponent(".swiftpm/configuration/mirrors.json")
            try await writeMirrorsConfiguration([dependency.path: "file://\(mirror.path)"], to: mirrors)
            let cacheDirectory = root.appendingPathComponent("cache")
            let scratch = root.appendingPathComponent("scratch")
            let mirrored = try await resolveIgnoringAmbientMirrorConfig(
                package: package, cache: cacheDirectory, scratch: scratch
            )
            #expect(mirrored.pins.map(\.identity) == ["mirrored"])

            try await writeMirrorsConfiguration([:], to: mirrors)
            let result = try await resolveIgnoringAmbientMirrorConfig(
                package: package, cache: cacheDirectory, scratch: scratch
            )

            #expect(result.pins.map(\.identity) == ["dependency"])
            #expect(try await ResolvedFile.read(packageDir: package).pins.map(\.identity) == ["dependency"])
        }
    }

    @Test
    func changingARegistryMirrorResolvesAgainWithTheNewIdentity() async throws {
        try await withLocalHTTPServer { server in
            try await withTemporaryDirectory { root in
                let archive = try await writeRegistryArchive(root: root)
                for identity in ["dependency", "other"] {
                    serveRegistryRelease(archive, scope: "swifterpm-tests", name: identity, server: server)
                }
                let configuration = root.appendingPathComponent("configuration")
                try await fileSystem.makeDirectory(at: configuration.absolutePath)
                try await fileSystem.atomicWrite(
                    #"{"registries":{"[default]":{"url":"\#(server.url(path: "").absoluteString)"}},"version":1}"#,
                    to: configuration.appendingPathComponent("registries.json")
                )
                let package = root.appendingPathComponent("App")
                try await writeRegistryAppPackageManifest(at: package, identity: "acme.dependency")
                let mirrors = package.appendingPathComponent(".swiftpm/configuration/mirrors.json")
                try await writeMirrorsConfiguration(["acme.dependency": "swifterpm-tests.dependency"], to: mirrors)
                let request = SwifterPMResolutionRequest(
                    packageDirectory: package,
                    cacheDirectory: root.appendingPathComponent("cache"),
                    scratchDirectory: root.appendingPathComponent("scratch"),
                    registryConfigurationPath: configuration,
                    disableSandbox: true,
                    disablePackageInfoCache: true,
                    quiet: true
                )
                let cold = try await withoutAmbientMirrorConfig { try await SwifterPM().resolve(request) }
                #expect(cold.pins.map(\.identity) == ["swifterpm-tests.dependency"])
                // A warm resolution caches the root manifest dump, with the mirror already applied.
                let warm = try await withoutAmbientMirrorConfig { try await SwifterPM().resolve(request) }
                #expect(warm.pins.map(\.identity) == ["swifterpm-tests.dependency"])

                try await writeMirrorsConfiguration(["acme.dependency": "swifterpm-tests.other"], to: mirrors)
                let requestsBefore = server.requestedPaths.count
                let second = try await withoutAmbientMirrorConfig { try await SwifterPM().resolve(request) }

                #expect(second.pins.map(\.identity) == ["swifterpm-tests.other"])
                let requested = server.requestedPaths.dropFirst(requestsBefore)
                #expect(!requested.isEmpty)
                #expect(requested.allSatisfy { $0.hasPrefix("/swifterpm-tests/other") })
            }
        }
    }

    /// A source archive with fixed timestamps, so its checksum (which SwiftPM records as a
    /// fingerprint outside the test directory) is the same on every run.
    private func writeRegistryArchive(root: URL) async throws -> Data {
        let source = root.appendingPathComponent("archive/dependency")
        try await writeLibraryPackageManifest(at: source, name: "Dependency")
        try await SystemProcess.run(
            "/usr/bin/find", [source.path, "-exec", "touch", "-t", "202601010000", "{}", "+"]
        )
        let archive = root.appendingPathComponent("archive/dependency.zip")
        try await SystemProcess.run(
            "/usr/bin/zip", ["-qrX", archive.path, "dependency"],
            workingDirectory: source.deletingLastPathComponent()
        )
        return try await fileSystem.readFile(at: archive.absolutePath)
    }

    private func serveRegistryRelease(_ archive: Data, scope: String, name: String, server: LocalHTTPServer) {
        let json = ["Content-Version": "1", "Content-Type": "application/json"]
        let release = "/\(scope)/\(name)/1.0.0"
        server.respond(
            to: "/\(scope)/\(name)",
            with: [.init(statusCode: 200, headers: json, body: #"{"releases":{"1.0.0":{}}}"#)]
        )
        server.respond(
            to: release,
            with: [
                .init(
                    statusCode: 200,
                    headers: json,
                    body: """
                    {"id":"\(scope).\(name)","version":"1.0.0","resources":[{"name":"source-archive",\
                    "type":"application/zip","checksum":"\(Hashing.sha256Hex(archive))"}],"metadata":{}}
                    """
                ),
            ]
        )
        server.respond(
            to: "\(release).zip",
            with: [.init(statusCode: 200, headers: ["Content-Version": "1", "Content-Type": "application/zip"], data: archive)]
        )
        server.respond(
            to: "\(release)/Package.swift",
            with: [
                .init(
                    statusCode: 200,
                    headers: ["Content-Version": "1", "Content-Type": "text/x-swift"],
                    body: """
                    // swift-tools-version: 6.0
                    import PackageDescription

                    let package = Package(
                        name: "Dependency",
                        products: [.library(name: "Dependency", targets: ["Dependency"])],
                        targets: [.target(name: "Dependency")]
                    )

                    """
                ),
            ]
        )
    }

    private func writeRegistryAppPackageManifest(at packageDir: URL, identity: String) async throws {
        try await fileSystem.makeDirectory(
            at: packageDir.appendingPathComponent("Sources/App").absolutePath,
            options: [.createTargetParentDirectories]
        )
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "App",
                dependencies: [.package(id: "\(identity)", exact: "1.0.0")],
                targets: [.target(name: "App", dependencies: [.product(name: "Dependency", package: "\(identity)")])]
            )
            """,
            to: packageDir.appendingPathComponent("Package.swift")
        )
        try await fileSystem.atomicWrite(
            "import Dependency\n", to: packageDir.appendingPathComponent("Sources/App/App.swift")
        )
    }

    @Test
    func pruningKeepsPinsNamedAfterTheirMirror() async throws {
        try await withTemporaryDirectory { root in
            let original = "https://git.invalid/acme/dependency.git"
            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(at: package, dependencyURL: original)
            let resolved = ResolvedPins(
                originHash: "stale",
                pins: [
                    ResolvedPin(
                        identity: "mirrored",
                        kind: "remoteSourceControl",
                        location: original,
                        state: ResolvedState(branch: nil, revision: "abc", version: "1.0.0")
                    ),
                ],
                version: 3
            )
            try await ResolvedFile.write(packageDir: package, resolved: resolved, mirrors: MirrorConfig())

            // Mirrors passed with `--config-path` are not visible to `dump-package`, which still
            // reports the dependency under its original identity.
            try await PackageResolver.pruneStalePinsIfNeeded(
                packageDir: package,
                scratchDir: root.appendingPathComponent("scratch"),
                cacheRoot: root.appendingPathComponent("cache"),
                mirrors: MirrorConfig([original: "https://proxy.example/acme/Mirrored.git"]),
                disableSandbox: true
            )

            #expect(try await ResolvedFile.read(packageDir: package).pins.map(\.identity) == ["mirrored"])
        }
    }

    @Test
    func pruningKeepsRegistryPinsThatReplacedSourceControlDependencies() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(
                at: package,
                dependencyURL: "https://example.invalid/Direct.git",
                dependencyName: "Direct"
            )
            let direct = ResolvedPin(
                identity: "example.direct",
                kind: "registry",
                location: "",
                state: .init(branch: nil, revision: nil, version: "1.0.0")
            )
            let orphan = ResolvedPin(
                identity: "orphan",
                kind: "remoteSourceControl",
                location: "https://example.invalid/Orphan.git",
                state: .init(branch: nil, revision: "abc", version: "1.0.0")
            )
            let scratch = root.appendingPathComponent("scratch")
            let directSource = scratch.appendingPathComponent("registry/downloads/example/direct/1.0.0")
            try await fileSystem.makeDirectory(at: directSource.absolutePath, options: [.createTargetParentDirectories])
            try await writeMinimalPackageManifest(at: directSource, name: "Direct")
            try await ResolvedFile.write(
                packageDir: package,
                resolved: .init(originHash: "stale", pins: [direct, orphan], version: 3),
                mirrors: MirrorConfig()
            )

            try await PackageResolver.pruneStalePinsIfNeeded(
                packageDir: package,
                scratchDir: scratch,
                cacheRoot: root.appendingPathComponent("cache"),
                mirrors: MirrorConfig(),
                disableSandbox: true,
                scmToRegistryTransformation: .replaceSCMWithRegistry
            )

            #expect(try await ResolvedFile.read(packageDir: package).pins.map(\.identity) == ["example.direct"])
        }
    }

    @Test
    func pruningFollowsTransitiveRegistryReplacement() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("App")
            try await fileSystem.makeDirectory(at: package.absolutePath, options: [.createTargetParentDirectories])
            try await fileSystem.atomicWrite(
                """
                // swift-tools-version: 6.0
                import PackageDescription
                let package = Package(name: "App", dependencies: [
                    .package(id: "example.direct", from: "1.0.0"),
                ])
                """,
                to: package.appendingPathComponent("Package.swift")
            )
            let direct = ResolvedPin(
                identity: "example.direct", kind: "registry", location: "",
                state: .init(branch: nil, revision: nil, version: "1.0.0")
            )
            let transitive = ResolvedPin(
                identity: "example.transitive", kind: "registry", location: "",
                state: .init(branch: nil, revision: nil, version: "1.0.0")
            )
            let scratch = root.appendingPathComponent("scratch")
            let directSource = scratch.appendingPathComponent("registry/downloads/example/direct/1.0.0")
            let transitiveSource = scratch.appendingPathComponent("registry/downloads/example/transitive/1.0.0")
            try await fileSystem.makeDirectory(at: directSource.absolutePath, options: [.createTargetParentDirectories])
            try await fileSystem.atomicWrite(
                """
                // swift-tools-version: 6.0
                import PackageDescription
                let package = Package(name: "Direct", dependencies: [
                    .package(url: "https://example.invalid/Transitive.git", from: "1.0.0"),
                ])
                """,
                to: directSource.appendingPathComponent("Package.swift")
            )
            try await writeMinimalPackageManifest(at: transitiveSource, name: "Transitive")
            try await ResolvedFile.write(
                packageDir: package,
                resolved: .init(originHash: "stale", pins: [direct, transitive], version: 3),
                mirrors: MirrorConfig()
            )

            try await PackageResolver.pruneStalePinsIfNeeded(
                packageDir: package, scratchDir: scratch,
                cacheRoot: root.appendingPathComponent("cache"), mirrors: MirrorConfig(),
                disableSandbox: true, scmToRegistryTransformation: .replaceSCMWithRegistry
            )

            #expect(Set(try await ResolvedFile.read(packageDir: package).pins.map(\.identity))
                == ["example.direct", "example.transitive"])
        }
    }

    @Test(arguments: ["", "registry.example-12345678/"])
    func pruningDropsUnreachableRegistryPinWithoutItsManifest(registryPrefix: String) async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("App")
            try await fileSystem.makeDirectory(at: package.absolutePath, options: [.createTargetParentDirectories])
            try await fileSystem.atomicWrite(
                """
                // swift-tools-version: 6.0
                import PackageDescription
                let package = Package(name: "App", dependencies: [
                    .package(id: "example.direct", from: "1.0.0"),
                ])
                """,
                to: package.appendingPathComponent("Package.swift")
            )
            let direct = ResolvedPin(
                identity: "example.direct", kind: "registry", location: "",
                state: .init(branch: nil, revision: nil, version: "1.0.0")
            )
            let orphan = ResolvedPin(
                identity: "example.orphan", kind: "registry", location: "",
                state: .init(branch: nil, revision: nil, version: "1.0.0")
            )
            let sourceOrphan = ResolvedPin(
                identity: "source-orphan", kind: "remoteSourceControl",
                location: "https://example.invalid/SourceOrphan.git",
                state: .init(branch: nil, revision: "abc", version: "1.0.0")
            )
            let scratch = root.appendingPathComponent("scratch")
            let subpath = "\(registryPrefix)example/direct/1.0.0"
            let directSource = scratch.appendingPathComponent("registry/downloads/\(subpath)")
            try await writeMinimalPackageManifest(at: directSource, name: "Direct")
            try await ResolvedFile.write(
                packageDir: package,
                resolved: .init(originHash: "stale", pins: [direct, orphan, sourceOrphan], version: 3),
                mirrors: MirrorConfig()
            )
            try await fileSystem.atomicWrite(
                JSONFormatter.prettyData([
                    "version": 7,
                    "object": [
                        "dependencies": [[
                            "packageRef": ["identity": "example.direct", "kind": "registry"],
                            "state": ["name": "registryDownload", "version": "1.0.0"],
                            "subpath": subpath,
                        ]],
                        "artifacts": [],
                    ],
                ]),
                to: scratch.appendingPathComponent("workspace-state.json")
            )

            try await PackageResolver.pruneStalePinsIfNeeded(
                packageDir: package, scratchDir: scratch,
                cacheRoot: root.appendingPathComponent("cache"), mirrors: MirrorConfig(),
                disableSandbox: true, scmToRegistryTransformation: .replaceSCMWithRegistry
            )

            #expect(try await ResolvedFile.read(packageDir: package).pins.map(\.identity) == ["example.direct"])
        }
    }

    @Test
    func pruningKeepsSourceControlPinsWithRegistryIdentities() async throws {
        try await withTemporaryDirectory { root in
            let location = "https://example.invalid/Direct.git"
            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(at: package, dependencyURL: location, dependencyName: "Direct")
            let direct = ResolvedPin(
                identity: "example.direct", kind: "remoteSourceControl", location: location,
                state: .init(branch: nil, revision: "abc", version: "1.0.0")
            )
            let orphan = ResolvedPin(
                identity: "orphan", kind: "remoteSourceControl",
                location: "https://example.invalid/Orphan.git",
                state: .init(branch: nil, revision: "def", version: "1.0.0")
            )
            let cachedSource = try Cache.sourcePath(root: root.appendingPathComponent("cache"), pin: direct)
            try await writeMinimalPackageManifest(at: cachedSource, name: "Direct")
            try await ResolvedFile.write(
                packageDir: package,
                resolved: .init(originHash: "stale", pins: [direct, orphan], version: 3),
                mirrors: MirrorConfig()
            )

            try await PackageResolver.pruneStalePinsIfNeeded(
                packageDir: package, scratchDir: root.appendingPathComponent("scratch"),
                cacheRoot: root.appendingPathComponent("cache"), mirrors: MirrorConfig(),
                disableSandbox: true, scmToRegistryTransformation: .useRegistryIdentityForSCM
            )

            #expect(try await ResolvedFile.read(packageDir: package).pins.map(\.identity) == ["example.direct"])
        }
    }

    private func resolveIgnoringAmbientMirrorConfig(
        package: URL,
        cache: URL,
        scratch: URL,
        skipUpdate: Bool = false
    ) async throws -> SwifterPMResolutionResult {
        try await withoutAmbientMirrorConfig {
            try await SwifterPM().resolve(
                .init(
                    packageDirectory: package,
                    cacheDirectory: cache,
                    scratchDirectory: scratch,
                    disableSandbox: true,
                    skipUpdate: skipUpdate,
                    disablePackageInfoCache: true,
                    quiet: true
                )
            )
        }
    }

    private func workspaceStateDependencies(scratch: URL) async throws -> [[String: Any]] {
        let state = try #require(
            try JSONSerialization.jsonObject(
                with: await fileSystem.readFile(
                    at: scratch.appendingPathComponent("workspace-state.json").absolutePath
                )
            ) as? [String: Any]
        )
        let object = try #require(state["object"] as? [String: Any])
        return try #require(object["dependencies"] as? [[String: Any]])
    }

    @Test
    func restoringAMirroredBinaryTargetDownloadsItFromTheMirror() async throws {
        try await withLocalHTTPServer { server in
            try await withTemporaryDirectory { root in
                let archive = root.appendingPathComponent("Framework.zip")
                try await writeXCFrameworkZip(at: archive, targetName: "Framework", marker: "mirrored")
                let data = try await fileSystem.readFile(at: archive.absolutePath)
                server.respond(to: "/Framework.zip", with: [.ok(data)])
                let original = "https://artifacts.invalid/Framework.zip"
                let request = try await mirroredBinaryTargetRestoreRequest(
                    root: root,
                    original: original,
                    mirror: server.url(path: "/Framework.zip"),
                    checksum: Hashing.sha256Hex(data)
                )

                try await restoreIgnoringAmbientMirrorConfig(request)

                let scratch = try #require(request.scratchDirectory)
                #expect(server.requestedPaths == ["/Framework.zip"])
                let restored = try await restoredBinaryArtifactMarker(scratch: scratch, identity: "app")
                #expect(restored == "mirrored")
                let state = try #require(
                    try JSONSerialization.jsonObject(
                        with: await fileSystem.readFile(
                            at: scratch.appendingPathComponent("workspace-state.json").absolutePath
                        )
                    ) as? [String: Any]
                )
                let object = try #require(state["object"] as? [String: Any])
                let artifacts = try #require(object["artifacts"] as? [[String: Any]])
                let source = try #require(artifacts.first?["source"] as? [String: Any])
                #expect(artifacts.count == 1)
                #expect(source["url"] as? String == original)
            }
        }
    }

    @Test
    func aMirrorServingTheWrongArtifactFailsNamingTheMirror() async throws {
        try await withLocalHTTPServer { server in
            try await withTemporaryDirectory { root in
                server.respond(to: "/Framework.zip", with: [.ok("<html>Sign in</html>")])
                let request = try await mirroredBinaryTargetRestoreRequest(
                    root: root,
                    original: "https://artifacts.invalid/Framework.zip",
                    mirror: server.url(path: "/Framework.zip"),
                    checksum: String(repeating: "0", count: 64)
                )

                let error = await #expect(throws: (any Error).self) {
                    try await restoreIgnoringAmbientMirrorConfig(request)
                }

                let message = String(describing: try #require(error))
                #expect(message.contains("checksum mismatch"))
                #expect(message.contains(server.url(path: "/Framework.zip").absoluteString))
            }
        }
    }

    @Test
    func theSourceControlTokenIsNotSentToAnArtifactHostItIsNotScopedTo() async throws {
        try await withLocalHTTPServer { server in
            try await withTemporaryDirectory { root in
                server.respond(to: "/Framework.zip", with: [.status(401)])
                var request = try await mirroredBinaryTargetRestoreRequest(
                    root: root,
                    original: "https://artifacts.invalid/Framework.zip",
                    mirror: server.url(path: "/Framework.zip"),
                    checksum: String(repeating: "0", count: 64)
                )
                // Only the token could authenticate this request, not the developer's netrc or keychain.
                request.netrc = .init(isEnabled: false, disableKeychain: true)

                let error = await #expect(throws: (any Error).self) {
                    try await withoutAmbientMirrorConfig(
                        adding: ["SWIFTPM_SOURCE_CONTROL_TOKEN": "ghp_secret"]
                    ) {
                        try await SwifterPM().restore(request)
                    }
                }

                #expect(server.requestedAuthorizations.allSatisfy { $0 == nil })
                #expect(!server.requestedAuthorizations.isEmpty)
                let message = String(describing: try #require(error))
                #expect(message.contains("SWIFTPM_SOURCE_CONTROL_TOKEN was not sent to 127.0.0.1"))
                #expect(message.contains("SWIFTERPM_SOURCE_CONTROL_TOKEN_HOSTS=*"))
                #expect(!message.contains("ghp_secret"))
            }
        }
    }

    @Test
    func theSourceControlTokenHostsOptInRestoresAPrivateArtifact() async throws {
        try await withLocalHTTPServer { server in
            try await withTemporaryDirectory { root in
                let archive = root.appendingPathComponent("Framework.zip")
                try await writeXCFrameworkZip(at: archive, targetName: "Framework", marker: "private")
                let data = try await fileSystem.readFile(at: archive.absolutePath)
                server.respond(to: "/Framework.zip", with: [.ok(data)])
                var request = try await mirroredBinaryTargetRestoreRequest(
                    root: root,
                    original: "https://artifacts.invalid/Framework.zip",
                    mirror: server.url(path: "/Framework.zip"),
                    checksum: Hashing.sha256Hex(data)
                )
                request.netrc = .init(isEnabled: false, disableKeychain: true)

                try await withoutAmbientMirrorConfig(adding: [
                    "SWIFTPM_SOURCE_CONTROL_TOKEN": "ghp_secret",
                    "SWIFTERPM_SOURCE_CONTROL_TOKEN_HOSTS": "*",
                ]) {
                    try await SwifterPM().restore(request)
                }

                #expect(server.requestedAuthorizations == [
                    "Basic " + Data("token:ghp_secret".utf8).base64EncodedString(),
                ])
                let scratch = try #require(request.scratchDirectory)
                #expect(try await restoredBinaryArtifactMarker(scratch: scratch, identity: "app") == "private")
            }
        }
    }

    /// A root package with one remote binary target, mirrored through the shared configuration
    /// directory passed as `--config-path`.
    private func mirroredBinaryTargetRestoreRequest(
        root: URL,
        original: String,
        mirror: URL,
        checksum: String
    ) async throws -> SwifterPMRestoreRequest {
        let package = root.appendingPathComponent("App")
        try await fileSystem.makeDirectory(at: package.absolutePath, options: [.createTargetParentDirectories])
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "App",
                targets: [
                    .binaryTarget(name: "Framework", url: "\(original)", checksum: "\(checksum)"),
                ]
            )
            """,
            to: package.appendingPathComponent("Package.swift")
        )
        try await fileSystem.atomicWrite(
            #"{"pins":[],"version":3}"#,
            to: package.appendingPathComponent("Package.resolved")
        )
        let configuration = root.appendingPathComponent("configuration")
        try await fileSystem.makeDirectory(at: configuration.absolutePath)
        try await writeMirrorsConfiguration(
            [original: mirror.absoluteString], to: configuration.appendingPathComponent("mirrors.json")
        )
        return SwifterPMRestoreRequest(
            packageDirectory: package,
            cacheDirectory: root.appendingPathComponent("cache"),
            scratchDirectory: root.appendingPathComponent("scratch"),
            registryConfigurationPath: configuration,
            disableSandbox: true,
            disablePackageInfoCache: true,
            quiet: true
        )
    }

    private func restoreIgnoringAmbientMirrorConfig(_ request: SwifterPMRestoreRequest) async throws {
        try await withoutAmbientMirrorConfig {
            try await SwifterPM().restore(request)
        }
    }

    private func withoutAmbientMirrorConfig<T>(
        adding overrides: [String: String] = [:],
        _ body: () async throws -> T
    ) async throws -> T {
        var environment = ProcessInfo.processInfo.environment
        environment["SWIFTPM_MIRROR_CONFIG"] = nil
        environment["SWIFTPM_SOURCE_CONTROL_TOKEN"] = nil
        environment["SWIFTPM_NETRC_DATA"] = nil
        environment["SWIFTERPM_SOURCE_CONTROL_TOKEN_HOSTS"] = nil
        environment.merge(overrides) { _, new in new }
        return try await Environment.$values.withValue(environment) {
            try await body()
        }
    }

    @Test
    func switchingVersionsBackAndForthKeepsEachVersionsCachedBinaryArtifact() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeBinaryDependencyPackageManifest(at: dependency, marker: "v1")
            try await initGitBinaryDependency(at: dependency, tags: ["1.0.0"])
            try await addCommitAndTagWithBinaryArtifact(at: dependency, tag: "2.0.0", marker: "v2")

            let package = root.appendingPathComponent("App")
            let scratch = root.appendingPathComponent("scratch")
            let request = SwifterPMResolutionRequest(
                packageDirectory: package,
                cacheDirectory: root.appendingPathComponent("cache"),
                scratchDirectory: scratch,
                disableSandbox: true,
                quiet: true
            )
            for version in ["1.0.0", "2.0.0", "1.0.0"] {
                try await writeBinaryAppPackageManifest(
                    at: package, dependencyURL: dependency.path, exactVersion: version
                )
                _ = try await SwifterPM().resolve(request)
            }

            try await fileSystem.remove(scratch.absolutePath)
            try await writeBinaryAppPackageManifest(
                at: package, dependencyURL: dependency.path, exactVersion: "2.0.0"
            )
            _ = try await SwifterPM().resolve(request)
            let restored = try await restoredBinaryArtifactMarker(scratch: scratch, identity: "dependency")
            #expect(restored == "v2")
        }
    }

    @Test
    func restoringAVersionWhoseCachedBinaryArtifactHoldsAnotherVersionReextractsIt() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeBinaryDependencyPackageManifest(at: dependency, marker: "v1")
            try await initGitBinaryDependency(at: dependency, tags: ["1.0.0"])
            try await addCommitAndTagWithBinaryArtifact(at: dependency, tag: "2.0.0", marker: "v2")

            let package = root.appendingPathComponent("App")
            let cacheDirectory = root.appendingPathComponent("cache")
            let scratch = root.appendingPathComponent("scratch")
            let request = SwifterPMResolutionRequest(
                packageDirectory: package,
                cacheDirectory: cacheDirectory,
                scratchDirectory: scratch,
                disableSandbox: true,
                quiet: true
            )
            for version in ["1.0.0", "2.0.0", "1.0.0", "2.0.0"] {
                try await fileSystem.remove(scratch.absolutePath)
                try await writeBinaryAppPackageManifest(
                    at: package, dependencyURL: dependency.path, exactVersion: version
                )
                _ = try await SwifterPM().resolve(request)
            }

            let entries = cacheDirectory.appendingPathComponent("artifacts/dependency")
            let restoredEntry = scratch.appendingPathComponent("artifacts/dependency/Framework")
                .resolvingSymlinksInPath()
            let otherEntry = try #require(
                try await fileSystem.contentsOfDirectory(at: entries).first {
                    fileSystem.isDirectoryAndNotSymlink($0)
                        && $0.lastPathComponent != restoredEntry.lastPathComponent
                }
            )
            try await fileSystem.remove(restoredEntry.absolutePath)
            try await fileSystem.makeDirectory(at: restoredEntry.absolutePath)
            try await fileSystem.copy(
                otherEntry.appendingPathComponent("Framework.xcframework").absolutePath,
                to: restoredEntry.appendingPathComponent("Framework.xcframework").absolutePath
            )

            try await fileSystem.remove(scratch.absolutePath)
            _ = try await SwifterPM().resolve(request)
            #expect(try await restoredBinaryArtifactMarker(scratch: scratch, identity: "dependency") == "v2")

            let inode: () async throws -> String = {
                try await SystemProcess.output(
                    "/usr/bin/stat",
                    ["-f", "%i", restoredEntry.appendingPathComponent("Framework.xcframework").path]
                )
            }
            let repaired = try await inode()
            try await fileSystem.remove(scratch.absolutePath)
            _ = try await SwifterPM().resolve(request)
            #expect(try await inode() == repaired)
        }
    }

    @Test
    func nativeResolvePrivatizesCachedCheckoutsWithoutAGitDirectory() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeBinaryDependencyPackageManifest(at: dependency, marker: "v1")
            try await initGitBinaryDependency(at: dependency, tags: ["1.0.0"])
            try await addCommitAndTagWithBinaryArtifact(at: dependency, tag: "2.0.0", marker: "v2")
            let other = root.appendingPathComponent("Other")
            try await writeLibraryPackageManifest(at: other, name: "Other")
            try await initGitDependency(at: other, tags: ["1.0.0"])

            let package = root.appendingPathComponent("App")
            let writeManifest: (String) async throws -> Void = { dependencyVersion in
                try await fileSystem.atomicWrite(
                    """
                    // swift-tools-version: 6.0
                    import PackageDescription
                    let package = Package(
                        name: "App",
                        products: [
                            .library(name: "App", targets: ["App"]),
                        ],
                        dependencies: [
                            .package(url: "\(dependency.path)", exact: "\(dependencyVersion)"),
                            .package(url: "\(other.path)", exact: "1.0.0"),
                        ],
                        targets: [
                            .target(name: "App", dependencies: [
                                .product(name: "Framework", package: "Dependency"),
                                .product(name: "Other", package: "Other"),
                            ]),
                        ]
                    )
                    """,
                    to: package.appendingPathComponent("Package.swift")
                )
            }
            try await writeManifest("1.0.0")
            try await fileSystem.atomicWrite(
                "public struct App {}\n", to: package.appendingPathComponent("Sources/App/App.swift")
            )

            let cacheDirectory = root.appendingPathComponent("cache")
            let scratch = root.appendingPathComponent("scratch")
            let request = SwifterPMResolutionRequest(
                packageDirectory: package,
                cacheDirectory: cacheDirectory,
                scratchDirectory: scratch,
                disableSandbox: true,
                quiet: true
            )
            _ = try await SwifterPM().resolve(request)
            let checkouts = scratch.appendingPathComponent("checkouts")
            let dependencySlot = checkouts.appendingPathComponent("dependency").resolvingSymlinksInPath()
            #expect(fileSystem.isSymlink(checkouts.appendingPathComponent("other")))

            try await writeManifest("2.0.0")
            _ = try await PackageResolver.resolveWithSwiftPackageManagerProcess(
                packageDir: package,
                scratchDir: scratch,
                cacheDir: cacheDirectory,
                registryConfigurationPath: nil,
                defaultRegistryURL: nil,
                disableSandbox: true,
                scmToRegistryTransformation: .disabled,
                useExistingResolvedFile: true,
                writeResolvedFile: true,
                forwardOutput: false
            )

            #expect(fileSystem.isDirectoryAndNotSymlink(checkouts.appendingPathComponent("other")))
            let committedArchive = try await SystemProcess.run(
                "/usr/bin/git", ["-C", dependency.path, "show", "1.0.0:Framework.zip"]
            ).stdout
            let slotArchive = try await fileSystem.readFile(
                at: dependencySlot.appendingPathComponent("Framework.zip").absolutePath
            )
            #expect(slotArchive == committedArchive)

            _ = try await SwifterPM().resolve(request)
            let restored = try await restoredBinaryArtifactMarker(scratch: scratch, identity: "dependency")
            #expect(restored == "v2")
        }
    }

    @Test
    func resolvingARevisionWhoseCachedSourceWasCheckedOutInPlaceRestoresThatRevisionsBinaryArtifact() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeBinaryDependencyPackageManifest(at: dependency, marker: "v1")
            try await initGitBinaryDependency(at: dependency, tags: ["1.0.0"])
            try await addCommitAndTagWithBinaryArtifact(at: dependency, tag: "2.0.0", marker: "v2")
            let revision1 = try await SystemProcess.output(
                "/usr/bin/git", ["-C", dependency.path, "rev-parse", "1.0.0"]
            ).trimmingCharacters(in: .whitespacesAndNewlines)

            let package = root.appendingPathComponent("App")
            try await writeBinaryAppPackageManifest(
                at: package,
                dependencyURL: dependency.path,
                exactVersion: "1.0.0"
            )
            let cacheDirectory = root.appendingPathComponent("cache")
            let scratch = root.appendingPathComponent("scratch")
            let request = SwifterPMResolutionRequest(
                packageDirectory: package,
                cacheDirectory: cacheDirectory,
                scratchDirectory: scratch,
                disableSandbox: true,
                quiet: true
            )
            _ = try await SwifterPM().resolve(request)

            let slot = cacheDirectory.appendingPathComponent("sources/dependency/1.0.0-\(revision1)")
            #expect(try await fileSystem.exists(slot.absolutePath))
            try await fileSystem.remove(slot.absolutePath)
            try await SystemProcess.run(
                "/usr/bin/git", ["clone", "--quiet", "--shared", "--no-checkout", dependency.path, slot.path]
            )
            try await SystemProcess.run("/usr/bin/git", ["-C", slot.path, "checkout", "--quiet", "-f", revision1])
            try await fileSystem.atomicWrite(
                revision1, to: slot.appendingPathComponent(WorkspaceRestorer.sourceRevisionMarkerFilename)
            )
            try await SystemProcess.run(
                "/usr/bin/find", [slot.path, "-type", "f", "-exec", "chmod", "a-w", "{}", "+"]
            )
            _ = try? await SystemProcess.run("/usr/bin/git", ["-C", slot.path, "checkout", "-f", "2.0.0"])
            #expect(
                try await SystemProcess.output("/usr/bin/git", ["-C", slot.path, "rev-parse", "HEAD"])
                    .trimmingCharacters(in: .whitespacesAndNewlines) == revision1
            )
            await #expect(throws: (any Error).self) {
                try await SystemProcess.run(
                    "/usr/bin/git", ["-C", slot.path, "diff-index", "--cached", "--quiet", "HEAD"]
                )
            }

            try await fileSystem.remove(scratch.absolutePath)
            try await fileSystem.remove(cacheDirectory.appendingPathComponent("artifacts").absolutePath)
            _ = try await SwifterPM().resolve(request)
            let restored = try await restoredBinaryArtifactMarker(scratch: scratch, identity: "dependency")
            #expect(restored == "v1")
        }
    }

    enum SourceAvailability: CaseIterable, Sendable {
        case cached, staleCheckout, coldLocalRepository, editedLocalRepository
    }

    @Test(arguments: SourceAvailability.allCases)
    func resolvePreservesValidTransitivePinsWhenTheResolvedFileOriginHashIsStale(
        sourceAvailability: SourceAvailability
    ) async throws {
        try await withTemporaryDirectory { root in
            let transitive = root.appendingPathComponent("Transitive")
            try await writeLibraryPackageManifest(at: transitive, name: "Transitive")
            try await initGitDependency(at: transitive, tags: ["1.0.0"])

            let direct = root.appendingPathComponent("Direct")
            try await writeLibraryPackageManifest(
                at: direct,
                name: "Direct",
                dependencyURL: transitive.path
            )
            try await initGitDependency(at: direct, tags: ["1.0.0"])

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(
                at: package,
                dependencyURL: direct.path,
                dependencyName: "Direct"
            )

            let cacheDirectory = root.appendingPathComponent("cache")
            let scratch = root.appendingPathComponent("scratch")
            let initial = try await SwifterPM().resolve(
                .init(
                    packageDirectory: package,
                    cacheDirectory: cacheDirectory,
                    scratchDirectory: scratch,
                    disableSandbox: true,
                    quiet: true
                )
            )
            #expect(initial.pins.first { $0.identity == "transitive" }?.version == "1.0.0")

            try await addCommitAndTag(at: transitive, tag: "1.1.0")
            try await writeLibraryPackageManifest(at: direct, name: "Direct")
            try await SystemProcess.run("git", ["add", "Package.swift", "Sources"], workingDirectory: direct)
            try await SystemProcess.run("git", ["commit", "-m", "Remove transitive dependency"], workingDirectory: direct)
            try await SystemProcess.run("git", ["tag", "2.0.0"], workingDirectory: direct)

            var staleResolved = try await ResolvedFile.read(packageDir: package)
            switch sourceAvailability {
            case .cached:
                break
            case .staleCheckout:
                try await writeAppPackageManifest(
                    at: package, dependencyURL: direct.path, exactVersion: "2.0.0", dependencyName: "Direct"
                )
                try await fileSystem.removePath(scratch)
                try await SystemProcess.run(
                    "swift", [
                        "package", "--replace-scm-with-registry", "--disable-sandbox",
                        "--package-path", package.path, "--scratch-path", scratch.path,
                        "--cache-path", cacheDirectory.path, "resolve",
                    ]
                )
                try await writeAppPackageManifest(at: package, dependencyURL: direct.path, dependencyName: "Direct")
                let directPin = try #require(staleResolved.pins.first { $0.identity == "direct" })
                try await fileSystem.removePath(Cache.sourcePath(root: cacheDirectory, pin: directPin))
            case .coldLocalRepository, .editedLocalRepository:
                try await fileSystem.removePath(scratch)
                try await fileSystem.removePath(cacheDirectory)
                if sourceAvailability == .editedLocalRepository {
                    try await fileSystem.atomicWrite(
                        "// swift-tools-version: 6.0\nunfinished manifest edit\n",
                        to: direct.appendingPathComponent("Package.swift")
                    )
                }
            }

            staleResolved.originHash = "stale"
            try await ResolvedFile.write(packageDir: package, resolved: staleResolved, mirrors: MirrorConfig())

            let resolved = try await SwifterPM().resolve(
                .init(
                    packageDirectory: package,
                    cacheDirectory: cacheDirectory,
                    scratchDirectory: scratch,
                    disableSandbox: true,
                    quiet: true
                )
            )
            #expect(resolved.pins.first { $0.identity == "transitive" }?.version == "1.0.0")
        }
    }

    @Test
    func resolveReplacesAnOldPinWhoseManifestRequiresANewerToolchain() async throws {
        try await withTemporaryDirectory { root in
            let dependency = root.appendingPathComponent("Dependency")
            try await writeLibraryPackageManifest(at: dependency, name: "Dependency")
            try await initGitDependency(at: dependency, tags: ["1.0.0"])
            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(at: package, dependencyURL: dependency.path)
            let cacheDirectory = root.appendingPathComponent("cache")
            let scratch = root.appendingPathComponent("scratch")
            let request = SwifterPMResolutionRequest(
                packageDirectory: package,
                cacheDirectory: cacheDirectory,
                scratchDirectory: scratch,
                disableSandbox: true,
                quiet: true
            )
            _ = try await SwifterPM().resolve(request)

            let incompatibleManifest = "// swift-tools-version: 999.0\nimport PackageDescription\n"
            try await fileSystem.atomicWrite(incompatibleManifest, to: dependency.appendingPathComponent("Package.swift"))
            try await SystemProcess.run("git", ["add", "Package.swift"], workingDirectory: dependency)
            try await SystemProcess.run("git", ["commit", "-m", "Require a newer toolchain"], workingDirectory: dependency)
            try await SystemProcess.run("git", ["tag", "2.0.0"], workingDirectory: dependency)
            let revision = try await SystemProcess.run("git", ["rev-parse", "HEAD"], workingDirectory: dependency)
            var seed = try await ResolvedFile.read(packageDir: package)
            seed.originHash = "stale"
            seed.pins[0].state.version = "2.0.0"
            seed.pins[0].state.revision = String(decoding: revision.stdout, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cached = try Cache.sourcePath(root: cacheDirectory, pin: seed.pins[0])
            try await fileSystem.atomicWrite(incompatibleManifest, to: cached.appendingPathComponent("Package.swift"))
            try await ResolvedFile.write(packageDir: package, resolved: seed, mirrors: MirrorConfig())

            let resolved = try await SwifterPM().resolve(request)

            #expect(resolved.pins.first?.version == "1.0.0")
            #expect(try await ResolvedFile.read(packageDir: package).pins.first?.state.version == "1.0.0")
        }
    }

    @Test
    func resolveDropsAnOrphanPinInsteadOfFetchingIt() async throws {
        // Reported on Slack: after removing a dependency from Package.swift, a
        // subsequent `tuist install` (SwifterPM.resolve) failed with SwiftPM's
        // "exhausted attempts to resolve the dependencies graph" error, still
        // asking for the removed pin. Root cause: `swift package resolve` tries
        // to fetch every pin it sees in Package.resolved — orphans included —
        // and if the orphan's location is broken (moved repo, private mirror
        // gone, revoked network access), the fetch aborts the entire resolve.
        //
        // The fix: when the resolved-file's originHash disagrees with the
        // current manifest, prune pins whose identity is not a declared
        // dependency of the root manifest (or any local package under it)
        // before handing the file to SwiftPM. Direct-dep versions stay locked;
        // the seed only loses pins whose identity is definitely no longer
        // referenced.
        //
        // Reproducing the failure exactly: after an initial resolve pins the
        // dependency, we splice an orphan pin whose remote does not exist into
        // Package.resolved, and stale the originHash so the read-if-current
        // fast path falls through. Without the prune, `swift package resolve`
        // tries to clone the orphan and errors out; with the prune, the orphan
        // never reaches SwiftPM and the resolve completes.
        try await withTemporaryDirectory { root in
            let kept = root.appendingPathComponent("Kept")
            try await writeLibraryPackageManifest(at: kept, name: "Kept")
            try await initGitDependency(at: kept, tags: ["1.0.0"])

            let package = root.appendingPathComponent("App")
            try await writeAppPackageManifest(
                at: package,
                dependencies: [(url: kept.path, product: "Kept")]
            )

            let cacheDirectory = root.appendingPathComponent("cache")
            let scratch = root.appendingPathComponent("scratch")

            _ = try await SwifterPM().resolve(
                .init(
                    packageDirectory: package,
                    cacheDirectory: cacheDirectory,
                    scratchDirectory: scratch,
                    disableSandbox: true,
                    quiet: true
                )
            )

            var pinned = try await ResolvedFile.read(packageDir: package)
            pinned.pins.append(
                ResolvedPin(
                    identity: "snapkit",
                    kind: "remoteSourceControl",
                    location:
                    "https://github.com/tuist/nonexistent-orphan-repository-do-not-create.git",
                    state: ResolvedState(
                        branch: nil,
                        revision: "0000000000000000000000000000000000000000",
                        version: "99.99.99"
                    )
                )
            )
            pinned.originHash = "0000000000000000000000000000000000000000000000000000000000000000"
            try await ResolvedFile.write(packageDir: package, resolved: pinned, mirrors: MirrorConfig())

            // A previous install would have written the orphan into
            // workspace-state.json alongside Package.resolved. Native SwiftPM
            // reads both, and only tries to fetch the orphan when its
            // workspace state agrees the checkout should exist. Reproduce that
            // pairing here or the resolve short-circuits and hides the bug.
            let workspaceStatePath = scratch.appendingPathComponent("workspace-state.json")
            var workspaceState = try JSONSerialization.jsonObject(
                with: await fileSystem.readFile(at: workspaceStatePath.absolutePath)
            ) as? [String: Any] ?? [:]
            var object = workspaceState["object"] as? [String: Any] ?? [:]
            var workspaceDependencies = object["dependencies"] as? [[String: Any]] ?? []
            workspaceDependencies.append([
                "basedOn": NSNull(),
                "packageRef": [
                    "identity": "snapkit",
                    "kind": "remoteSourceControl",
                    "location":
                        "https://github.com/tuist/nonexistent-orphan-repository-do-not-create.git",
                    "name": "SnapKit",
                ],
                "state": [
                    "checkoutState": [
                        "revision": "0000000000000000000000000000000000000000",
                        "version": "99.99.99",
                    ],
                    "name": "sourceControlCheckout",
                ],
                "subpath": "SnapKit",
            ])
            object["dependencies"] = workspaceDependencies
            workspaceState["object"] = object
            try await fileSystem.atomicWrite(
                JSONSerialization.data(withJSONObject: workspaceState, options: [.prettyPrinted]),
                to: workspaceStatePath
            )

            let reresolved = try await SwifterPM().resolve(
                .init(
                    packageDirectory: package,
                    cacheDirectory: cacheDirectory,
                    scratchDirectory: scratch,
                    disableSandbox: true,
                    quiet: true
                )
            )
            #expect(reresolved.pins.map(\.identity) == ["kept"])

            let onDisk = try await ResolvedFile.read(packageDir: package)
            #expect(onDisk.pins.map(\.identity) == ["kept"])
        }
    }

    @Test
    func resolveAddsADependencyALocalPackageStartsDeclaringWhileTheRootManifestIsUnchanged() async throws {
        // The resolved file's originHash only covers the root Package.swift, so a
        // local package that starts declaring a remote dependency (an edit, or a
        // `Context.environment` branch) must not keep the previous pins.
        try await withTemporaryDirectory { root in
            let kept = root.appendingPathComponent("Kept")
            try await writeLibraryPackageManifest(at: kept, name: "Kept")
            try await initGitDependency(at: kept, tags: ["1.0.0"])

            let extra = root.appendingPathComponent("Extra")
            try await writeLibraryPackageManifest(at: extra, name: "Extra")
            try await initGitDependency(at: extra, tags: ["1.0.0"])

            let feature = root.appendingPathComponent("Feature")
            try await writeLocalFeaturePackageManifest(at: feature, dependencyURL: nil)

            let package = root.appendingPathComponent("App")
            try await fileSystem.makeDirectory(
                at: package.absolutePath, options: [.createTargetParentDirectories]
            )
            try await fileSystem.atomicWrite(
                """
                // swift-tools-version: 6.0
                import PackageDescription

                let package = Package(
                    name: "App",
                    dependencies: [
                        .package(path: "../Feature"),
                        .package(url: "\(kept.path)", exact: "1.0.0"),
                    ]
                )
                """,
                to: package.appendingPathComponent("Package.swift")
            )

            let cacheDirectory = root.appendingPathComponent("cache")
            let scratch = root.appendingPathComponent("scratch")
            let request = SwifterPMResolutionRequest(
                packageDirectory: package,
                cacheDirectory: cacheDirectory,
                scratchDirectory: scratch,
                disableSandbox: true,
                quiet: true
            )
            _ = try await SwifterPM().resolve(request)
            _ = try await SwifterPM().resolve(request)

            try await writeLocalFeaturePackageManifest(at: feature, dependencyURL: extra.path)

            let reresolved = try await SwifterPM().resolve(request)
            #expect(Set(reresolved.pins.map(\.identity)) == ["extra", "kept"])

            let onDisk = try await ResolvedFile.read(packageDir: package)
            #expect(Set(onDisk.pins.map(\.identity)) == ["extra", "kept"])
        }
    }

    @Test
    func resolveOrLoadKeepsTheResolvedFileWhenALocalPackageOnlyTestsAgainstAnUnpinnedDependency() async throws {
        // SwiftPM does not pin a local package's test-only dependencies. The
        // unreachable location makes a fall-through to `swift package resolve` fail.
        try await withTemporaryDirectory { root in
            let package = try await writeCurrentResolvedFileWithLocalFeature(
                at: root,
                featureDependencies: #".package(url: "https://example.invalid/tuist/test-only", exact: "1.0.0"),"#,
                featureTargets: """
                .target(name: "Feature"),
                .testTarget(name: "FeatureTests", dependencies: [
                    "Feature",
                    .product(name: "TestOnly", package: "test-only"),
                ]),
                """,
                pins: []
            )

            let resolved = try await resolveOrLoadPreferringTheResolvedFile(packageDir: package, root: root)

            #expect(resolved.pins.map(\.identity) == ["kept"])
        }
    }

    @Test
    func resolveOrLoadMatchesARegistryPinToTheSourceControlDependencyItReplaced() async throws {
        // SwiftPM does not always record `originalLocation` on a registry pin that
        // replaced a source-control dependency. The unreachable location makes a
        // fall-through to `swift package resolve` fail.
        try await withTemporaryDirectory { root in
            let package = try await writeCurrentResolvedFileWithLocalFeature(
                at: root,
                featureDependencies: #".package(url: "https://example.invalid/tuist/replaced", from: "1.0.0"),"#,
                featureTargets: """
                .target(name: "Feature", dependencies: [
                    .product(name: "Replaced", package: "replaced"),
                ]),
                """,
                pins: [
                    ResolvedPin(
                        identity: "tuist.replaced",
                        kind: "registry",
                        location: "",
                        state: ResolvedState(branch: nil, revision: nil, version: "1.2.0")
                    ),
                ]
            )

            let resolved = try await resolveOrLoadPreferringTheResolvedFile(packageDir: package, root: root)

            #expect(resolved.pins.map(\.identity) == ["kept", "tuist.replaced"])
        }
    }

    @Test
    func nativeColdPathIsUsedWhenTheSharedCacheOnlyContainsOtherPackages() async throws {
        try await withTemporaryDirectory { root in
            let package = root.appendingPathComponent("App")
            try await writeMinimalPackageManifest(at: package, name: "App")
            let cache = try await Cache(root: root.appendingPathComponent("cache"))
            let cachedPin = ResolvedPin(
                identity: "cached",
                kind: "remoteSourceControl",
                location: "https://example.com/cached.git",
                state: .init(branch: nil, revision: "aaaaaaaa", version: "1.0.0")
            )
            let missingPin = ResolvedPin(
                identity: "missing",
                kind: "remoteSourceControl",
                location: "https://example.com/missing.git",
                state: .init(branch: nil, revision: "bbbbbbbb", version: "1.0.0")
            )
            let cachedSource = try cache.sourcePath(pin: cachedPin)
            try await fileSystem.makeDirectory(
                at: cachedSource.absolutePath,
                options: [.createTargetParentDirectories]
            )
            try await writeMinimalPackageManifest(at: cachedSource, name: "Cached")
            try await ResolvedFile.write(
                packageDir: package,
                resolved: .init(originHash: "origin", pins: [missingPin], version: 3),
                mirrors: MirrorConfig()
            )

            #expect(
                try await PackageResolver.shouldUseNativeColdPath(
                    packageDir: package,
                    cacheRoot: cache.root,
                    registryConfig: RegistryConfig()
                )
            )
        }
    }

    @Test
    func registryPinsKeepTheRestorationPathWhenTheCacheHoldsTheRelease() async throws {
        try await withTemporaryDirectory { root in
            let graph = try await writeMixedRegistryAndSourceControlGraph(
                root: root, cachesSourcePin: true, cachesRegistryPin: true
            )

            #expect(
                try await !PackageResolver.shouldUseNativeColdPath(
                    packageDir: graph.package,
                    cacheRoot: graph.cache.root,
                    registryConfig: graph.registryConfig
                )
            )
        }
    }

    @Test
    func registryPinsUseTheNativeColdPathWhenTheCacheMissesTheRelease() async throws {
        try await withTemporaryDirectory { root in
            let graph = try await writeMixedRegistryAndSourceControlGraph(
                root: root, cachesSourcePin: true, cachesRegistryPin: false
            )

            #expect(
                try await PackageResolver.shouldUseNativeColdPath(
                    packageDir: graph.package,
                    cacheRoot: graph.cache.root,
                    registryConfig: graph.registryConfig
                )
            )
        }
    }

    @Test
    func registryPinsUseTheNativeColdPathWhenTheCachedReleaseHasNoChecksumMarker() async throws {
        try await withTemporaryDirectory { root in
            let graph = try await writeMixedRegistryAndSourceControlGraph(
                root: root, cachesSourcePin: true, cachesRegistryPin: true
            )
            try await fileSystem.remove(
                graph.cachedRegistrySource
                    .appendingPathComponent(WorkspaceRestorer.registryChecksumMarkerFilename)
                    .absolutePath
            )

            #expect(
                try await PackageResolver.shouldUseNativeColdPath(
                    packageDir: graph.package,
                    cacheRoot: graph.cache.root,
                    registryConfig: graph.registryConfig
                )
            )
        }
    }

    @Test
    func aMissingSourcePinUsesTheNativeColdPathEvenWithACachedRegistryRelease() async throws {
        try await withTemporaryDirectory { root in
            let graph = try await writeMixedRegistryAndSourceControlGraph(
                root: root, cachesSourcePin: false, cachesRegistryPin: true
            )

            #expect(
                try await PackageResolver.shouldUseNativeColdPath(
                    packageDir: graph.package,
                    cacheRoot: graph.cache.root,
                    registryConfig: graph.registryConfig
                )
            )
        }
    }

    private struct MixedGraph {
        let package: URL
        let cache: Cache
        let registryConfig: RegistryConfig
        let cachedRegistrySource: URL
    }

    private func writeMixedRegistryAndSourceControlGraph(
        root: URL,
        cachesSourcePin: Bool,
        cachesRegistryPin: Bool
    ) async throws -> MixedGraph {
        let registryURL = "https://registry.example.com"
        let package = root.appendingPathComponent("App")
        try await writeMinimalPackageManifest(at: package, name: "App")
        let cache = try await Cache(root: root.appendingPathComponent("cache"))
        let sourcePin = ResolvedPin(
            identity: "dependency",
            kind: "remoteSourceControl",
            location: "https://example.com/dependency.git",
            state: .init(branch: nil, revision: "aaaaaaaa", version: "1.0.0")
        )
        let registryPin = ResolvedPin(
            identity: "example.package",
            kind: "registry",
            location: "",
            state: .init(branch: nil, revision: nil, version: "1.1.4")
        )
        if cachesSourcePin {
            let cachedSource = try cache.sourcePath(pin: sourcePin)
            try await fileSystem.makeDirectory(
                at: cachedSource.absolutePath,
                options: [.createTargetParentDirectories]
            )
            try await writeMinimalPackageManifest(at: cachedSource, name: "Dependency")
        }
        let cachedRegistrySource = cache.registrySourcePath(
            identity: registryPin.identity,
            version: try registryPin.versionString(),
            registryURL: registryURL
        )
        if cachesRegistryPin {
            try await fileSystem.makeDirectory(
                at: cachedRegistrySource.absolutePath,
                options: [.createTargetParentDirectories]
            )
            try await writeMinimalPackageManifest(at: cachedRegistrySource, name: "Package")
            try await fileSystem.atomicWrite(
                "abcdef1234567890\n",
                to: cachedRegistrySource.appendingPathComponent(
                    WorkspaceRestorer.registryChecksumMarkerFilename
                )
            )
        }
        try await ResolvedFile.write(
            packageDir: package,
            resolved: .init(originHash: "origin", pins: [registryPin, sourcePin], version: 3),
            mirrors: MirrorConfig()
        )
        return MixedGraph(
            package: package,
            cache: cache,
            registryConfig: try await RegistryConfig.load(
                packageDir: package, configPath: nil, defaultRegistryURL: registryURL
            ),
            cachedRegistrySource: cachedRegistrySource
        )
    }

    private func addCommitAndTag(at dependency: URL, tag: String) async throws {
        // Move the working tree forward by a commit so the new tag points at a
        // distinct commit — SwiftPM collapses same-commit tags into a single
        // version, and never advances past the earliest one.
        try await fileSystem.atomicWrite(
            "public struct Marker_\(tag.replacingOccurrences(of: ".", with: "_")) {}\n",
            to: dependency.appendingPathComponent("Sources/Dependency/Marker_\(tag).swift")
        )
        try await SystemProcess.run("git", ["add", "Sources"], workingDirectory: dependency)
        try await SystemProcess.run(
            "git", ["commit", "-m", "bump to \(tag)"], workingDirectory: dependency
        )
        try await SystemProcess.run("git", ["tag", tag], workingDirectory: dependency)
    }

    private func writeBinaryDependencyPackageManifest(
        at packageDir: URL,
        targetName: String = "Framework",
        marker: String
    ) async throws {
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "Dependency",
                products: [
                    .library(name: "\(targetName)", targets: ["\(targetName)"]),
                ],
                targets: [
                    .binaryTarget(name: "\(targetName)", path: "\(targetName).zip"),
                ]
            )
            """,
            to: packageDir.appendingPathComponent("Package.swift")
        )
        try await writeXCFrameworkZip(
            at: packageDir.appendingPathComponent("\(targetName).zip"),
            targetName: targetName,
            marker: marker
        )
    }

    private func writeBinaryAppPackageManifest(
        at packageDir: URL,
        dependencyURL: String,
        exactVersion: String,
        productName: String = "Framework"
    ) async throws {
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "App",
                products: [
                    .library(name: "App", targets: ["App"]),
                ],
                dependencies: [
                    .package(url: "\(dependencyURL)", exact: "\(exactVersion)"),
                ],
                targets: [
                    .target(name: "App", dependencies: [
                        .product(name: "\(productName)", package: "Dependency"),
                    ]),
                ]
            )
            """,
            to: packageDir.appendingPathComponent("Package.swift")
        )
        try await fileSystem.atomicWrite(
            "public struct App {}\n",
            to: packageDir.appendingPathComponent("Sources/App/App.swift")
        )
    }

    private func addCommitAndTagWithBinaryArtifact(
        at dependency: URL,
        tag: String,
        targetName: String = "Framework",
        marker: String
    ) async throws {
        try await writeXCFrameworkZip(
            at: dependency.appendingPathComponent("\(targetName).zip"),
            targetName: targetName,
            marker: marker
        )
        try await SystemProcess.run("git", ["add", "\(targetName).zip"], workingDirectory: dependency)
        try await SystemProcess.run(
            "git", ["commit", "-m", "bump to \(tag)"], workingDirectory: dependency
        )
        try await SystemProcess.run("git", ["tag", tag], workingDirectory: dependency)
    }

    private func writeXCFrameworkZip(at zipPath: URL, targetName: String, marker: String) async throws {
        let archiveRoot = zipPath.deletingLastPathComponent()
            .appendingPathComponent(".xcframework-build-\(UUID().uuidString)")
        let framework = archiveRoot.appendingPathComponent("\(targetName).xcframework")
        try await fileSystem.makeDirectory(
            at: framework.absolutePath, options: [.createTargetParentDirectories]
        )
        try await fileSystem.atomicWrite(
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
                  <string>\(targetName).framework</string>
                  <key>SupportedArchitectures</key>
                  <array>
                    <string>arm64</string>
                  </array>
                  <key>SupportedPlatform</key>
                  <string>macos</string>
                </dict>
              </array>
              <key>Marker</key>
              <string>\(marker)</string>
            </dict>
            </plist>
            """,
            to: framework.appendingPathComponent("Info.plist")
        )
        if try await fileSystem.exists(zipPath.absolutePath) {
            try await fileSystem.remove(zipPath.absolutePath)
        }
        try await SystemProcess.run(
            "/usr/bin/zip",
            ["-qry", zipPath.path, "\(targetName).xcframework"],
            workingDirectory: archiveRoot
        )
        try await fileSystem.remove(archiveRoot.absolutePath)
    }

    private func restoredBinaryArtifactMarker(
        scratch: URL,
        identity: String,
        targetName: String = "Framework"
    ) async throws -> String {
        let infoPlist = scratch
            .appendingPathComponent("artifacts")
            .appendingPathComponent(identity)
            .appendingPathComponent(targetName)
            .appendingPathComponent("\(targetName).xcframework")
            .appendingPathComponent("Info.plist")
        let contents = String(
            decoding: try await fileSystem.readFile(at: infoPlist.absolutePath), as: UTF8.self
        )
        guard let markerStart = contents.range(of: "<key>Marker</key>\n  <string>") else {
            throw ToolError.message("\(infoPlist.path) has no Marker key")
        }
        let remainder = contents[markerStart.upperBound...]
        guard let markerEnd = remainder.range(of: "</string>") else {
            throw ToolError.message("\(infoPlist.path) has a malformed Marker value")
        }
        return String(remainder[..<markerEnd.lowerBound])
    }

    private func initGitBinaryDependency(
        at dependency: URL, tags: [String], targetName: String = "Framework"
    ) async throws {
        try await SystemProcess.run("git", ["init"], workingDirectory: dependency)
        try await SystemProcess.run(
            "git", ["config", "user.name", "SwifterPM Tests"], workingDirectory: dependency
        )
        try await SystemProcess.run(
            "git", ["config", "user.email", "tests@example.com"], workingDirectory: dependency
        )
        try await SystemProcess.run(
            "git", ["add", "Package.swift", "\(targetName).zip"], workingDirectory: dependency
        )
        try await SystemProcess.run("git", ["commit", "-m", "Initial"], workingDirectory: dependency)
        for tag in tags {
            try await SystemProcess.run("git", ["tag", tag], workingDirectory: dependency)
        }
    }

    private func initGitDependency(at dependency: URL, tags: [String]) async throws {
        try await SystemProcess.run("git", ["init"], workingDirectory: dependency)
        try await SystemProcess.run(
            "git", ["config", "user.name", "SwifterPM Tests"], workingDirectory: dependency
        )
        try await SystemProcess.run(
            "git", ["config", "user.email", "tests@example.com"], workingDirectory: dependency
        )
        try await SystemProcess.run(
            "git", ["add", "Package.swift", "Sources"], workingDirectory: dependency
        )
        try await SystemProcess.run("git", ["commit", "-m", "Initial"], workingDirectory: dependency)
        for tag in tags {
            try await SystemProcess.run("git", ["tag", tag], workingDirectory: dependency)
        }
    }

    private func writeLibraryPackageManifest(
        at packageDir: URL,
        name: String,
        dependencyURL: String
    ) async throws {
        try await fileSystem.makeDirectory(
            at: packageDir.appendingPathComponent("Sources/\(name)").absolutePath,
            options: [.createTargetParentDirectories]
        )
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "\(name)",
                products: [
                    .library(name: "\(name)", targets: ["\(name)"]),
                ],
                dependencies: [
                    .package(url: "\(dependencyURL)", from: "1.0.0"),
                ],
                targets: [
                    .target(name: "\(name)", dependencies: [
                        .product(name: "Transitive", package: "Transitive"),
                    ]),
                ]
            )
            """,
            to: packageDir.appendingPathComponent("Package.swift")
        )
        try await fileSystem.atomicWrite(
            "import Transitive\npublic struct \(name) {}\n",
            to: packageDir.appendingPathComponent("Sources/\(name)/\(name).swift")
        )
    }

    private func writeCurrentResolvedFileWithLocalFeature(
        at root: URL,
        featureDependencies: String,
        featureTargets: String,
        pins: [ResolvedPin]
    ) async throws -> URL {
        let feature = root.appendingPathComponent("Feature")
        try await fileSystem.makeDirectory(
            at: feature.appendingPathComponent("Sources/Feature").absolutePath,
            options: [.createTargetParentDirectories]
        )
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "Feature",
                products: [
                    .library(name: "Feature", targets: ["Feature"]),
                ],
                dependencies: [
                    \(featureDependencies)
                ],
                targets: [
                    \(featureTargets)
                ]
            )
            """,
            to: feature.appendingPathComponent("Package.swift")
        )

        let package = root.appendingPathComponent("App")
        try await fileSystem.makeDirectory(
            at: package.absolutePath, options: [.createTargetParentDirectories]
        )
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "App",
                dependencies: [
                    .package(path: "../Feature"),
                    .package(url: "https://example.invalid/tuist/kept", exact: "1.0.0"),
                ]
            )
            """,
            to: package.appendingPathComponent("Package.swift")
        )
        let kept = ResolvedPin(
            identity: "kept",
            kind: "remoteSourceControl",
            location: "https://example.invalid/tuist/kept",
            state: ResolvedState(
                branch: nil,
                revision: "0000000000000000000000000000000000000000",
                version: "1.0.0"
            )
        )
        try await ResolvedFile.write(
            packageDir: package,
            resolved: ResolvedPins(
                originHash: try await ResolvedFile.packageOriginHash(packageDir: package),
                pins: [kept] + pins,
                version: 3
            ),
            mirrors: MirrorConfig()
        )
        return package
    }

    private func resolveOrLoadPreferringTheResolvedFile(packageDir: URL, root: URL) async throws -> ResolvedPins {
        try await PackageResolver.resolveOrLoad(
            packageDir: packageDir,
            scratchDir: root.appendingPathComponent("scratch"),
            cache: Cache(root: root.appendingPathComponent("cache")),
            registryConfig: RegistryConfig(),
            mirrors: MirrorConfig(),
            disableSandbox: true,
            scmToRegistryTransformation: .disabled,
            preferResolvedFile: true,
            readOnly: false,
            skipUpdate: false,
            writeResolvedFile: false,
            progress: nil
        )
    }

    private func writeLocalFeaturePackageManifest(at packageDir: URL, dependencyURL: String?) async throws {
        try await fileSystem.makeDirectory(
            at: packageDir.appendingPathComponent("Sources/Feature").absolutePath,
            options: [.createTargetParentDirectories]
        )
        let dependencies = dependencyURL.map { #".package(url: "\#($0)", exact: "1.0.0"),"# } ?? ""
        let productDependencies = dependencyURL == nil
            ? ""
            : #".product(name: "Extra", package: "Extra"),"#
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "Feature",
                products: [
                    .library(name: "Feature", targets: ["Feature"]),
                ],
                dependencies: [
                    \(dependencies)
                ],
                targets: [
                    .target(name: "Feature", dependencies: [
                        \(productDependencies)
                    ]),
                ]
            )
            """,
            to: packageDir.appendingPathComponent("Package.swift")
        )
        try await fileSystem.atomicWrite(
            "public struct Feature {}\n",
            to: packageDir.appendingPathComponent("Sources/Feature/Feature.swift")
        )
    }

    private func writeLibraryPackageManifest(at packageDir: URL, name: String) async throws {
        try await fileSystem.makeDirectory(
            at: packageDir.appendingPathComponent("Sources/\(name)").absolutePath,
            options: [.createTargetParentDirectories]
        )
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "\(name)",
                products: [
                    .library(name: "\(name)", targets: ["\(name)"]),
                ],
                targets: [
                    .target(name: "\(name)"),
                ]
            )
            """,
            to: packageDir.appendingPathComponent("Package.swift")
        )
        try await fileSystem.atomicWrite(
            "public struct \(name) {}\n",
            to: packageDir.appendingPathComponent("Sources/\(name)/\(name).swift")
        )
    }

    private func writeAppPackageManifest(
        at packageDir: URL,
        dependencyURL: String,
        exactVersion: String = "1.0.0",
        fromVersion: String? = nil,
        dependencyName: String = "Dependency",
        toolsVersion: String = "6.0"
    ) async throws {
        try await fileSystem.makeDirectory(
            at: packageDir.appendingPathComponent("Sources/App").absolutePath,
            options: [.createTargetParentDirectories]
        )
        let dependencyLine =
            if let fromVersion {
                #".package(url: "\#(dependencyURL)", from: "\#(fromVersion)"),"#
            } else {
                #".package(url: "\#(dependencyURL)", exact: "\#(exactVersion)"),"#
            }
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: \(toolsVersion)
            import PackageDescription

            let package = Package(
                name: "App",
                products: [
                    .library(name: "App", targets: ["App"]),
                ],
                dependencies: [
                    \(dependencyLine)
                ],
                targets: [
                    .target(name: "App", dependencies: [
                        .product(name: "\(dependencyName)", package: "\(dependencyName)"),
                    ]),
                ]
            )
            """,
            to: packageDir.appendingPathComponent("Package.swift")
        )
        try await fileSystem.atomicWrite(
            "import Dependency\npublic struct App {}\n",
            to: packageDir.appendingPathComponent("Sources/App/App.swift")
        )
    }

    private func writeAppPackageManifest(
        at packageDir: URL,
        dependencies: [(url: String, product: String)]
    ) async throws {
        try await fileSystem.makeDirectory(
            at: packageDir.appendingPathComponent("Sources/App").absolutePath,
            options: [.createTargetParentDirectories]
        )
        let dependencyLines = dependencies
            .map { #".package(url: "\#($0.url)", exact: "1.0.0"),"# }
            .joined(separator: "\n        ")
        let productLines = dependencies
            .map { #".product(name: "\#($0.product)", package: "\#($0.product)"),"# }
            .joined(separator: "\n            ")
        let importLines = dependencies
            .map { "import \($0.product)" }
            .joined(separator: "\n")
        try await fileSystem.atomicWrite(
            """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "App",
                products: [
                    .library(name: "App", targets: ["App"]),
                ],
                dependencies: [
                    \(dependencyLines)
                ],
                targets: [
                    .target(name: "App", dependencies: [
                        \(productLines)
                    ]),
                ]
            )
            """,
            to: packageDir.appendingPathComponent("Package.swift")
        )
        try await fileSystem.atomicWrite(
            "\(importLines)\npublic struct App {}\n",
            to: packageDir.appendingPathComponent("Sources/App/App.swift")
        )
    }
}
