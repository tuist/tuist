import Foundation
import Synchronization
import Testing
@testable import SwifterPMCore
#if canImport(TestCoverageAttribution)
    import TestCoverageAttribution
#endif

@Suite(.coverageAttribution)
struct SupportTests {
    @Test
    func resolutionCredentialsDoNotChangeManifestFingerprints() async throws {
        let manifest = ["PATH": "/usr/bin:/bin", "PACKAGE_FEATURE": "enabled"]
        var firstFingerprint: String?
        for token in ["first", "second"] {
            let resolution = manifest.merging(["GITHUB_TOKEN": token], uniquingKeysWith: { _, new in new })
            try await Environment.withManifestEnvironment(manifest, resolutionEnvironment: resolution) {
                let process = try await SystemProcess.run("/usr/bin/env", [], customEnvironment: Environment.resolution)
                #expect(process.stdoutString.contains("GITHUB_TOKEN=\(token)"))
                let dumpProcess = try await SystemProcess.run("/usr/bin/env", [], customEnvironment: Environment.manifestValues)
                #expect(!dumpProcess.stdoutString.contains("GITHUB_TOKEN="))
                let fingerprint = ManifestEnvironmentFingerprint.current()
                if let firstFingerprint {
                    #expect(fingerprint == firstFingerprint)
                } else {
                    firstFingerprint = fingerprint
                }
            }
        }
        #expect(Environment.manifestValues == nil)
        #expect(Environment.resolutionValues == nil)
    }

    @Test
    func omittedResolutionEnvironmentPreservesExistingManifestContract() async throws {
        let manifest = ["PACKAGE_FEATURE": "enabled"]
        try await Environment.withManifestEnvironment(manifest) {
            #expect(Environment.resolution == manifest)
            try await Environment.withManifestEnvironment(nil) {
                #expect(Environment.manifest == manifest)
                #expect(Environment.resolution == manifest)
            }
        }
    }

    @Test
    func nestedManifestOverrideDoesNotInheritOuterResolverCredentials() async throws {
        try await Environment.withManifestEnvironment(["PACKAGE_FEATURE": "outer"], resolutionEnvironment: ["TOKEN": "outer"]) {
            try await Environment.withManifestEnvironment(["PACKAGE_FEATURE": "inner"]) {
                #expect(Environment.resolution == ["PACKAGE_FEATURE": "inner"])
            }
            #expect(Environment.resolution == ["TOKEN": "outer"])
        }
    }

    @Test
    func customProcessEnvironmentDoesNotInheritExcludedVariables() async throws {
        let result = try await SystemProcess.run(
            "/usr/bin/env",
            [],
            customEnvironment: ["SWIFTERPM_TEST_RETAINED": "value"]
        )

        #expect(result.stdoutString.contains("SWIFTERPM_TEST_RETAINED=value"))
        #expect(!result.stdoutString.contains("HOME="))
    }

    @Test
    func customProcessEnvironmentWithoutPathTakesTheProcessPathButNotItsFingerprint() async throws {
        try await Environment.$values.withValue(["PATH": "/swifterpm-process/bin:/usr/bin", "HOME": "/home"]) {
            try await Environment.withManifestEnvironment(["PACKAGE_FEATURE": "enabled"]) {
                let inherited = try await SystemProcess.run("/usr/bin/env", [], customEnvironment: Environment.manifestValues)
                #expect(inherited.stdoutString.contains("PATH=/swifterpm-process/bin:/usr/bin"))
                #expect(!inherited.stdoutString.contains("HOME="))
                #expect(ManifestEnvironmentFingerprint.current()
                    == ManifestEnvironmentFingerprint.digest(for: ["PACKAGE_FEATURE": "enabled"]))
            }
            let own = try await SystemProcess.run("/usr/bin/env", [], customEnvironment: ["PATH": "/own/bin"])
            #expect(own.stdoutString.contains("PATH=/own/bin\n"))
        }
    }

    @Test
    func hashingAndRevisionHelpersAreStable() {
        let expected = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        #expect(Hashing.sha256Hex(Data("abc".utf8)) == expected)
        #expect(Hashing.stable("abc") == expected)
    }

    @Test
    func atomicWriteCreatesParentDirectories() async throws {
        try await withTemporaryDirectory { root in
            let path = root.appendingPathComponent("nested/file.txt")
            try await fileSystem.atomicWrite("hello", to: path)

            let data = try await fileSystem.readFile(at: path.absolutePath)
            #expect(String(data: data, encoding: .utf8) == "hello")
        }
    }

    @Test
    func systemProcessDrainsStdoutAndStderr() async throws {
        let result = try await SystemProcess.run("/bin/sh", ["-c", "printf out; printf err >&2"])

        #expect(result.stdoutString == "out")
        #expect(result.stderrString == "err")
    }

    @Test
    func forwardedProcessFailureCarriesItsStandardError() async throws {
        let error = await #expect(throws: ToolError.self) {
            try await SystemProcess.run(
                "/bin/sh", ["-c", "printf 'error: boom' >&2; exit 3"], forwardOutput: true
            )
        }

        #expect(error?.description == "error: boom")
    }

    @Test
    func forwardedProcessFailureWithoutStandardErrorFallsBackToItsStatus() async throws {
        let error = await #expect(throws: ToolError.self) {
            try await SystemProcess.run("/bin/sh", ["-c", "exit 1"], forwardOutput: true)
        }

        #expect(error?.description == "exited(1)")
    }

    @Test
    func binaryArtifactHeadersAskForRawBytesExactly() async throws {
        let url = try #require(URL(string: "https://api.github.com/repos/tuist/tuist/releases/assets/1.zip"))
        let headers = try await HTTPClient.binaryArtifactHeaders(for: url)

        #expect(headers["Accept"] == "application/octet-stream")
    }

    @Test
    func concurrentTaskMapPreservesInputOrder() async throws {
        let values = [0, 1, 2, 3]
        let mapped = try await ConcurrentTasks.map(values, maxConcurrentTasks: 4) { value in
            try await Task.sleep(nanoseconds: UInt64((values.count - value) * 1_000_000))
            return value
        }

        #expect(mapped == values)
    }

    @Test
    func filesystemHelpersFlattenAndSymlinkDirectory() async throws {
        try await withTemporaryDirectory { root in
            let source = root.appendingPathComponent("source")
            let nested = root.appendingPathComponent("outer/nested")
            try await fileSystem.makeDirectory(at: source.absolutePath, options: [.createTargetParentDirectories])
            try await fileSystem.makeDirectory(at: nested.absolutePath, options: [.createTargetParentDirectories])
            try await fileSystem.atomicWrite(
                "value", to: source.appendingPathComponent("file.txt")
            )
            try await fileSystem.atomicWrite(
                "nested", to: nested.appendingPathComponent("nested.txt")
            )

            try await fileSystem.flattenSingleDirectory(root.appendingPathComponent("outer"))
            #expect(
                try await fileSystem.exists(root.appendingPathComponent("outer/nested.txt").absolutePath)
            )

            let destination = root.appendingPathComponent("destination")
            try await fileSystem.replaceWithSymlinkedDirectory(
                source: source, destination: destination
            )
            #expect(try await fileSystem.exists(destination.absolutePath))
            #expect(!(fileSystem.isDirectoryAndNotSymlink(destination)))
            #expect(
                try await fileSystem.exists(destination.appendingPathComponent("file.txt").absolutePath)
            )
            let data = try await fileSystem.readFile(at: destination.appendingPathComponent("file.txt").absolutePath)
            #expect(String(data: data, encoding: .utf8) == "value")
            #expect(
                !(fileSystem.isDirectoryAndNotSymlink(
                    destination.appendingPathComponent("file.txt")
                ))
            )
        }
    }

    @Test
    func cachedDirectoryReplacementAutomaticModeCopiesOnCI() async throws {
        try await Environment.$values.withValue(["CI": "1"]) {
            try await withTemporaryDirectory { root in
                let source = root.appendingPathComponent("source")
                let nested = source.appendingPathComponent("nested")
                let destination = root.appendingPathComponent("destination")
                try await fileSystem.makeDirectory(at: nested.absolutePath, options: [.createTargetParentDirectories])
                try await fileSystem.atomicWrite(
                    "value", to: nested.appendingPathComponent("file.txt")
                )

                try await fileSystem.replaceWithCachedDirectory(
                    source: source, destination: destination
                )

                #expect(fileSystem.isDirectoryAndNotSymlink(destination))
                #expect(
                    try await fileSystem.exists(destination.appendingPathComponent("nested/file.txt").absolutePath)
                )
                let data = try await fileSystem.readFile(at: destination.appendingPathComponent("nested/file.txt").absolutePath)
                #expect(String(data: data, encoding: .utf8) == "value")
            }
        }
    }

    @Test
    func cachedDirectoryReplacementAutomaticModeSymlinksOutsideCI() async throws {
        try await Environment.$values.withValue([:]) {
            try await withTemporaryDirectory { root in
                let source = root.appendingPathComponent("source")
                let nested = source.appendingPathComponent("nested")
                let destination = root.appendingPathComponent("destination")
                try await fileSystem.makeDirectory(at: nested.absolutePath, options: [.createTargetParentDirectories])
                try await fileSystem.atomicWrite(
                    "value", to: nested.appendingPathComponent("file.txt")
                )

                try await fileSystem.replaceWithCachedDirectory(
                    source: source, destination: destination
                )

                #expect(!(fileSystem.isDirectoryAndNotSymlink(destination)))
                #expect(
                    try await fileSystem.exists(destination.appendingPathComponent("nested/file.txt").absolutePath)
                )
                let data = try await fileSystem.readFile(at: destination.appendingPathComponent("nested/file.txt").absolutePath)
                #expect(String(data: data, encoding: .utf8) == "value")
            }
        }
    }

    @Test(arguments: [[:], ["CI": "1"]], [false, true])
    func cachedDirectoryReplacementMovesReplacedDirectoryIntoTrash(
        environment: [String: String], registryDownload: Bool
    ) async throws {
        try await Environment.$values.withValue(environment) {
            try await withTemporaryDirectory { root in
                let source = root.appendingPathComponent("cache/source")
                let scratch = root.appendingPathComponent("scratch")
                let destination = scratch.appendingPathComponent("checkouts/destination")
                let trash = ScratchTrash(scratchDir: scratch)
                try await fileSystem.atomicWrite("cached", to: source.appendingPathComponent("Package.swift"))
                try await fileSystem.atomicWrite("private", to: destination.appendingPathComponent("Package.swift"))
                let replacedInode = try #require(inode(destination))

                if registryDownload {
                    try await fileSystem.replaceWithRegistryDownloadDirectory(
                        source: source, destination: destination, trash: trash
                    )
                } else {
                    try await fileSystem.replaceWithCachedDirectory(source: source, destination: destination, trash: trash)
                }

                #expect(try await fileSystem.readTextFile(
                    at: destination.appendingPathComponent("Package.swift").absolutePath
                ) == "cached")
                let entries = try await fileSystem.contentsOfDirectory(at: trash.directory)
                #expect(entries.map { inode($0) } == [replacedInode])
                #expect(try await fileSystem.readTextFile(
                    at: try #require(entries.first).appendingPathComponent("Package.swift").absolutePath
                ) == "private")
            }
        }
    }

    @Test
    func registryDownloadReplacementAutomaticModeSymlinksContentsOutsideCI() async throws {
        try await Environment.$values.withValue([:]) {
            try await withTemporaryDirectory { root in
                let source = root.appendingPathComponent("source")
                let nested = source.appendingPathComponent("nested")
                let destination = root.appendingPathComponent("destination")
                try await fileSystem.makeDirectory(at: nested.absolutePath, options: [.createTargetParentDirectories])
                try await fileSystem.atomicWrite(
                    "value", to: nested.appendingPathComponent("file.txt")
                )
                try await fileSystem.atomicWrite(
                    "manifest", to: source.appendingPathComponent("Package.swift")
                )

                try await fileSystem.replaceWithRegistryDownloadDirectory(
                    source: source, destination: destination
                )

                #expect(fileSystem.isDirectoryAndNotSymlink(destination))
                #expect(!(fileSystem.isDirectoryAndNotSymlink(destination.appendingPathComponent("nested"))))
                #expect(
                    !(fileSystem.isDirectoryAndNotSymlink(
                        destination.appendingPathComponent("Package.swift"))))
                #expect(
                    try await fileSystem.exists(destination.appendingPathComponent("nested/file.txt").absolutePath))
                let data = try await fileSystem.readFile(at: destination.appendingPathComponent("nested/file.txt").absolutePath)
                #expect(String(data: data, encoding: .utf8) == "value")
            }
        }
    }

    @Test
    func registryDownloadReplacementAutomaticModeCopiesOnContinuousIntegration() async throws {
        try await Environment.$values.withValue(["CI": "1"]) {
            try await withTemporaryDirectory { root in
                let source = root.appendingPathComponent("source")
                let nested = source.appendingPathComponent("nested")
                let destination = root.appendingPathComponent("destination")
                try await fileSystem.makeDirectory(at: nested.absolutePath, options: [.createTargetParentDirectories])
                try await fileSystem.atomicWrite(
                    "value", to: nested.appendingPathComponent("file.txt")
                )

                try await fileSystem.replaceWithRegistryDownloadDirectory(
                    source: source, destination: destination
                )

                #expect(fileSystem.isDirectoryAndNotSymlink(destination))
                #expect(fileSystem.isDirectoryAndNotSymlink(destination.appendingPathComponent("nested")))
                #expect(
                    try await fileSystem.exists(destination.appendingPathComponent("nested/file.txt").absolutePath))
            }
        }
    }

    @Test
    func registryDownloadReplacementSymlinksContentsWhenConfigured() async throws {
        try await Environment.withCachedDirectoryMaterialization(.symlink) {
            try await withTemporaryDirectory { root in
                let source = root.appendingPathComponent("source")
                let nested = source.appendingPathComponent("nested")
                let destination = root.appendingPathComponent("destination")
                try await fileSystem.makeDirectory(at: nested.absolutePath, options: [.createTargetParentDirectories])
                try await fileSystem.atomicWrite(
                    "value", to: nested.appendingPathComponent("file.txt")
                )

                try await fileSystem.replaceWithRegistryDownloadDirectory(
                    source: source, destination: destination
                )

                #expect(fileSystem.isDirectoryAndNotSymlink(destination))
                #expect(!(fileSystem.isDirectoryAndNotSymlink(destination.appendingPathComponent("nested"))))
                #expect(
                    try await fileSystem.exists(destination.appendingPathComponent("nested/file.txt").absolutePath))
            }
        }
    }

    @Test
    func cachedDirectoryReplacementSymlinksOnCIWhenConfigured() async throws {
        try await Environment.$values.withValue([
            "CI": "1",
        ]) {
            try await Environment.withCachedDirectoryMaterialization(.symlink) {
                try await withTemporaryDirectory { root in
                    let source = root.appendingPathComponent("source")
                    let nested = source.appendingPathComponent("nested")
                    let destination = root.appendingPathComponent("destination")
                    try await fileSystem.makeDirectory(at: nested.absolutePath, options: [.createTargetParentDirectories])
                    try await fileSystem.atomicWrite(
                        "value", to: nested.appendingPathComponent("file.txt")
                    )

                    try await fileSystem.replaceWithCachedDirectory(
                        source: source, destination: destination
                    )

                    #expect(!(fileSystem.isDirectoryAndNotSymlink(destination)))
                    #expect(
                        try await fileSystem.exists(destination.appendingPathComponent("nested/file.txt").absolutePath)
                    )
                }
            }
        }
    }

    @Test
    func cachedDirectoryReplacementCopiesOutsideCIWhenConfigured() async throws {
        try await Environment.withCachedDirectoryMaterialization(.copy) {
            try await withTemporaryDirectory { root in
                let source = root.appendingPathComponent("source")
                let destination = root.appendingPathComponent("destination")
                try await fileSystem.makeDirectory(at: source.absolutePath, options: [.createTargetParentDirectories])
                try await fileSystem.atomicWrite(
                    "value", to: source.appendingPathComponent("file.txt")
                )

                try await fileSystem.replaceWithCachedDirectory(
                    source: source, destination: destination
                )

                #expect(fileSystem.isDirectoryAndNotSymlink(destination))
                #expect(
                    try await fileSystem.exists(destination.appendingPathComponent("file.txt").absolutePath)
                )
            }
        }
    }

    @Test
    func ciDetectionMatchesAubeEnvironmentLogic() {
        Environment.$values.withValue([:]) {
            #expect(!Environment.isCI)
        }
        Environment.$values.withValue(["CI": ""]) {
            #expect(Environment.isCI)
        }
        Environment.$values.withValue(["GITHUB_RUN_ID": "123"]) {
            #expect(Environment.isCI)
        }
        Environment.$values.withValue(["BUILD_NUMBER": "123"]) {
            #expect(Environment.isCI)
        }
    }

    @Test
    func temporaryDirectoryAndFileSafeNameUseScopedPaths() async throws {
        try await withTemporaryDirectory { root in
            let temp = try await fileSystem.temporaryDirectory(in: root)

            #expect(temp.path.hasPrefix(root.path))
            #expect(try await fileSystem.exists(temp.absolutePath))
            #expect(SafeFileName.make("a/b:c") == "a_b_c")
        }
    }

    @Test
    func sourceControlTokenBeatsNetrcAndKeychain() async throws {
        let header = try await HTTPAuthorization.prioritizedHeader(
            sourceControlToken: "environment-token",
            netrcCredential: RegistryCredential(user: "user", password: "file-token"),
            keychain: { Issue.record("keychain consulted despite environment token"); return nil }
        )
        #expect(header == "Basic " + Data("token:environment-token".utf8).base64EncodedString())
    }

    @Test
    func netrcCredentialBeatsKeychainWithAnEmptyEnvironmentToken() async throws {
        let credential = RegistryCredential(user: "user", password: "file-token")
        let header = try await HTTPAuthorization.prioritizedHeader(
            sourceControlToken: "",
            netrcCredential: credential,
            keychain: { Issue.record("keychain consulted despite netrc credentials"); return nil }
        )
        #expect(header == "Basic " + Data("user:file-token".utf8).base64EncodedString())
    }

    @Test
    func keychainIsUsedWhenOtherHTTPProvidersMiss() async throws {
        let header = try await HTTPAuthorization.prioritizedHeader(
            sourceControlToken: nil, netrcCredential: nil,
            keychain: { RegistryCredential(user: "keychain", password: "credential") }
        )
        #expect(header == "Basic " + Data("keychain:credential".utf8).base64EncodedString())
    }

    @Test
    func noHTTPProvidersProducesNoHeader() async throws {
        #expect(try await HTTPAuthorization.prioritizedHeader(
            sourceControlToken: nil, netrcCredential: nil, keychain: { nil }
        ) == nil)
    }

    @Test(arguments: [
        // Default hosts over HTTPS, with or without the default port.
        ("https://github.com/o/r/releases/download/1.0/A.zip", nil, true),
        ("https://API.GitHub.com:443/repos/o/r/releases/assets/1", nil, true),
        // Any other host, a look-alike, another port, plain HTTP or embedded credentials do not.
        ("https://artifacts.example.com/A.zip", nil, false),
        ("https://github.com.attacker.example/A.zip", nil, false),
        ("https://github.com:8443/A.zip", nil, false),
        ("http://github.com/A.zip", nil, false),
        ("https://user:pass@github.com/A.zip", nil, false),
        // Listed hosts opt in, a port only when listed with it; `*` restores SwiftPM's behaviour.
        ("https://artifacts.example.com/A.zip", " Artifacts.Example.com , other.example", true),
        ("https://artifacts.example.com:8443/A.zip", "artifacts.example.com", false),
        ("https://artifacts.example.com:8443/A.zip", "artifacts.example.com:8443", true),
        ("https://artifacts.example.com:443/A.zip", "artifacts.example.com:443", true),
        ("http://artifacts.example.com/A.zip", "artifacts.example.com", false),
        ("http://artifacts.example.com/A.zip", "*", true),
    ] as [(String, String?, Bool)])
    func sourceControlEnvironmentTokenIsScopedToGitHubAndListedHosts(
        location: String, hosts: String?, sent: Bool
    ) async throws {
        var environment = [
            "SWIFTPM_SOURCE_CONTROL_TOKEN": "environment-token",
            "GITHUB_TOKEN": "unrelated-token",
        ]
        environment["SWIFTERPM_SOURCE_CONTROL_TOKEN_HOSTS"] = hosts
        let netrc = Netrc(configuration: .init(disableKeychain: true), sources: [])
        let header = try await Environment.$values.withValue(environment) {
            try await Environment.withNetrc(netrc) {
                try await HTTPAuthorization.header(for: try #require(URL(string: location)))
            }
        }
        #expect(header == (sent ? "Basic " + Data("token:environment-token".utf8).base64EncodedString() : nil))
    }

    private static func tokenEntry(_ host: String) -> String {
        "machine \(host) login token password s3cret\n"
    }

    private static let gitHubTokenEntries = tokenEntry("api.github.com") + tokenEntry("github.com")

    private static func inline(_ data: String) -> NetrcSource {
        NetrcSource(origin: .environment, machines: NetrcParser.machines(in: data))
    }

    private static func file(_ data: String) -> NetrcSource {
        NetrcSource(origin: .file, machines: NetrcParser.machines(in: data))
    }

    @Test(arguments: [
        // GitHub only, without registries; the file needs no `--netrc`.
        (nil, nil, [NetrcSource](), SwifterPMNetrcConfiguration(), [String](), gitHubTokenEntries, [String](), false),
        // Listed hosts (netrc has no ports) ahead of inline entries, which selected SwiftPM's registry provider.
        (
            "Other.example:8443, artifacts.example.com",
            "machine github.com login me password mine\nmachine private.example login me password mine",
            [NetrcSource](),
            SwifterPMNetrcConfiguration(disableKeychain: true),
            [String](),
            tokenEntry("api.github.com") + tokenEntry("artifacts.example.com") + tokenEntry("github.com")
                + tokenEntry("other.example") + "machine private.example login me password mine\n",
            ["--netrc", "--disable-keychain"],
            false
        ),
        // `*` answers every host first, as SwiftPM's environment provider did.
        (
            "*", nil, [file("machine github.com login me password mine")], SwifterPMNetrcConfiguration(),
            [String](), "default login token password s3cret\n", [String](), false
        ),
        // A registry reading netrc (`--netrc`) keeps the file entry it chose; it never gets the token.
        (
            "registry.example.com", nil,
            [file("machine registry.example.com login old password first\nmachine registry.example.com login reg password last")],
            SwifterPMNetrcConfiguration(isEnabled: false, forcesNetrc: true),
            ["registry.example.com"],
            "machine registry.example.com login reg password last\n" + gitHubTokenEntries,
            ["--netrc"],
            false
        ),
        // Inline netrc selects the registry provider: a registry without an inline entry gets no file credential.
        (
            nil, "machine github.com login me password mine",
            [file("machine registry.example.com login reg password file")],
            SwifterPMNetrcConfiguration(),
            ["registry.example.com"],
            gitHubTokenEntries,
            ["--netrc"],
            false
        ),
        // `*` would answer a registry its provider gave no credential, so the default is withheld with a warning,
        // and the token goes to GitHub as without `*`, ahead of the file's entries.
        (
            "*", nil, [file("machine private.example login me password mine")],
            SwifterPMNetrcConfiguration(forcesNetrc: true),
            ["registry.example.com"], gitHubTokenEntries + "machine private.example login me password mine\n",
            ["--netrc"], true
        ),
        // An entry netrc cannot represent is skipped on its own, with a warning; the rest still go through.
        (
            nil, nil, [file("machine bad.example login me password \"has#hash\"\nmachine ok.example login me password ok")],
            SwifterPMNetrcConfiguration(), [String](),
            gitHubTokenEntries + "machine ok.example login me password ok\n", [String](), true
        ),
    ] as [(String?, String?, [NetrcSource], SwifterPMNetrcConfiguration, [String], String, [String], Bool)])
    func nativeSwiftPMGetsCredentialsOnlyThroughAPrivateNetrcFile(
        hosts: String?, inlineData: String?, sources: [NetrcSource], configuration: SwifterPMNetrcConfiguration,
        registries: [String], netrcFile: String, arguments: [String], warns: Bool
    ) {
        var environment = ["PATH": "/usr/bin", "SWIFTPM_SOURCE_CONTROL_TOKEN": "s3cret"]
        environment["SWIFTERPM_SOURCE_CONTROL_TOKEN_HOSTS"] = hosts
        environment["SWIFTPM_NETRC_DATA"] = inlineData
        let warnings = Mutex([String]())
        let recordWarning: @Sendable (String) -> Void = { message in warnings.withLock { $0.append(message) } }
        let credentials = Environment.$warningHandler.withValue(recordWarning) {
            HTTPAuthorization.nativeCredentials(
                environment: environment, netrc: Netrc(configuration: configuration, sources: sources),
                registryHosts: registries, supportsEnvironmentCredentials: true
            )
        }

        var expected = environment
        expected["SWIFTPM_SOURCE_CONTROL_TOKEN"] = nil
        expected["SWIFTPM_NETRC_DATA"] = nil
        #expect(credentials.environment == expected)
        #expect(credentials.netrcFile == netrcFile)
        #expect(credentials.netrcArguments == arguments)
        let recorded = warnings.withLock { $0 }
        #expect(recorded.isEmpty != warns)
        #expect(!recorded.contains { $0.contains("s3cret") || $0.contains("has#hash") })
    }

    @Test(arguments: [true, false])
    func nativeSwiftPMNeverKeepsCredentialsInItsEnvironment(registrySettingsAreKnown: Bool) {
        let warnings = Mutex([String]())
        let recordWarning: @Sendable (String) -> Void = { message in warnings.withLock { $0.append(message) } }
        let environment = [
            "PATH": "/usr/bin",
            "SWIFTPM_SOURCE_CONTROL_TOKEN": "s3cret",
            "SWIFTPM_NETRC_DATA": "machine a login b password n3trc",
        ]
        let credentials = Environment.$warningHandler.withValue(recordWarning) {
            HTTPAuthorization.nativeCredentials(
                environment: environment,
                netrc: .empty,
                // Unknown settings withhold both; a toolchain without environment providers ignored them anyway.
                registryHosts: registrySettingsAreKnown ? [] : nil,
                supportsEnvironmentCredentials: !registrySettingsAreKnown
            )
        }
        #expect(credentials == .init(environment: ["PATH": "/usr/bin"], netrcFile: nil, netrcArguments: nil))
        let recorded = warnings.withLock { $0 }
        #expect(recorded.count == (registrySettingsAreKnown ? 0 : 1))
        #expect(!recorded.contains { $0.contains("s3cret") || $0.contains("n3trc") })
    }

    @Test
    func nativeSwiftPMKeepsItsEnvironmentWithoutCredentials() {
        let credentials = HTTPAuthorization.nativeCredentials(
            environment: ["PATH": "/usr/bin"], netrc: .empty, registryHosts: nil, supportsEnvironmentCredentials: true
        )
        #expect(credentials == .init(environment: ["PATH": "/usr/bin"], netrcFile: nil, netrcArguments: nil))
    }

    @Test
    func netrcStillAuthenticatesHostsTheSourceControlTokenSkips() async throws {
        try await withTemporaryDirectory { root in
            let netrcFile = root.appendingPathComponent("netrc")
            try await fileSystem.atomicWrite(
                "machine artifacts.example.com login ci password from-file", to: netrcFile
            )
            let netrc = try await Netrc.resolve(SwifterPMNetrcConfiguration(path: netrcFile, disableKeychain: true), environment: [:]
            )
            let header = try await Environment.$values.withValue([
                "SWIFTPM_SOURCE_CONTROL_TOKEN": "environment-token",
            ]) {
                try await Environment.withNetrc(netrc) {
                    try await HTTPAuthorization.header(
                        for: try #require(URL(string: "https://artifacts.example.com/A.zip"))
                    )
                }
            }
            #expect(header == "Basic " + Data("ci:from-file".utf8).base64EncodedString())
        }
    }

    @Test(arguments: ["https://api.github.com/asset", "https://artifacts.example.com/asset"])
    func providerTokensDoNotAuthenticateHTTPArtifacts(location: String) async throws {
        let netrc = Netrc(configuration: .init(disableKeychain: true), sources: [])
        let header = try await Environment.$values.withValue([
            "SWIFTERPM_GITHUB_TOKEN": "explicit-api-token",
            "SWIFTERPM_GITLAB_TOKEN": "explicit-api-token",
            "GITHUB_TOKEN": "github-token", "GH_TOKEN": "gh-token",
            "GITLAB_TOKEN": "gitlab-token", "CI_JOB_TOKEN": "job-token",
        ]) {
            try await Environment.withNetrc(netrc) {
                try await HTTPAuthorization.header(for: try #require(URL(string: location)))
            }
        }
        #expect(header == nil)
    }

    @Test
    func gitEnvironmentMatchesNativeDefaultsWithoutOverridingUserConfiguration() {
        Environment.$values.withValue([:]) {
            #expect(SystemProcess.nonInteractiveGitEnvironment == [
                "GIT_TERMINAL_PROMPT": "0", "GIT_SSH_COMMAND": "ssh -oBatchMode=yes",
            ])
        }
        Environment.$values.withValue([
            "GIT_TERMINAL_PROMPT": "1", "GIT_SSH_COMMAND": "custom-ssh",
        ]) {
            #expect(SystemProcess.nonInteractiveGitEnvironment == [
                "GIT_TERMINAL_PROMPT": "1", "GIT_SSH_COMMAND": "custom-ssh",
            ])
        }
    }

    @Test
    func realpathFollowsSymlinksAndKeepsThePathWhenItCannotResolve() async throws {
        try await withTemporaryDirectory { directory in
            let target = directory.appendingPathComponent("Target")
            try await fileSystem.makeDirectory(
                at: target.absolutePath, options: [.createTargetParentDirectories]
            )
            let link = directory.appendingPathComponent("Link")
            try await fileSystem.createSymbolicLink(from: link.absolutePath, to: target.absolutePath)
            let absent = directory.appendingPathComponent("Absent/Deep")

            #expect(
                PathCanonicalizer.realpath(link).path
                    == PathCanonicalizer.realpath(directory).appendingPathComponent("Target").path)
            // Nothing to resolve: the caller still needs the path it asked about, not a
            // truncated prefix of it.
            #expect(PathCanonicalizer.realpath(absent).path == absent.standardizedFileURL.path)
        }
    }
}
