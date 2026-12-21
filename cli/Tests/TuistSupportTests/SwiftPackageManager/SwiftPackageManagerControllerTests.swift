import Foundation
import SwifterPMCore
import Synchronization
import TSCUtility
import TuistCore
import TuistProcess
import TuistTesting
import XcodeGraph
import XCTest
@testable import TuistSupport

private final class RecordingSwifterPM: SwifterPMResolving {
    struct NativeRun: Equatable {
        var arguments: [String]
        var environment: [String: String]
        var netrcFile: String
    }

    private struct State {
        var resolveRequests: [SwifterPMResolutionRequest] = []
        var updateRequests: [SwifterPMResolutionRequest] = []
        var nativeRuns: [NativeRun] = []
    }

    private let state = Mutex(State())

    var resolveRequests: [SwifterPMResolutionRequest] {
        state.withLock { $0.resolveRequests }
    }

    var updateRequests: [SwifterPMResolutionRequest] {
        state.withLock { $0.updateRequests }
    }

    func resolveDependencies(_ request: SwifterPMResolutionRequest) async throws {
        state.withLock { $0.resolveRequests.append(request) }
    }

    func updateDependencies(_ request: SwifterPMResolutionRequest) async throws {
        state.withLock { $0.updateRequests.append(request) }
    }

    var nativeRuns: [NativeRun] {
        state.withLock { $0.nativeRuns }
    }

    func runNativeSwiftPackage(
        arguments: [String], environment: [String: String], netrcFile: String, printOutput _: Bool
    ) async throws {
        state.withLock { $0.nativeRuns.append(NativeRun(arguments: arguments, environment: environment, netrcFile: netrcFile)) }
    }
}

final class SwiftPackageManagerControllerTests: TuistUnitTestCase {
    private var subject: SwiftPackageManagerController!
    private var swifterPM: RecordingSwifterPM!

    override func setUp() {
        super.setUp()

        swifterPM = RecordingSwifterPM()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM
        )
    }

    override func tearDown() {
        subject = nil
        swifterPM = nil

        super.tearDown()
    }

    func test_resolve() async throws {
        // Given
        let path = try temporaryPath()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { ["TUIST_USE_SWIFTERPM": "0"] }
        )
        mockCommandRunner.succeedCommand([
            "swift",
            "package",
            "--package-path",
            path.pathString,
            "--replace-scm-with-registry",
            "resolve",
        ])

        // When
        try await subject.resolve(
            at: path,
            arguments: ["--replace-scm-with-registry"],
            printOutput: false
        )
    }

    func test_resolve_when_swifterpm_is_enabled() async throws {
        // Given
        let path = try temporaryPath()
        let scratchPath = try temporaryPath()
        let cachePath = try temporaryPath()
        let configPath = try temporaryPath()
        let packageInfoCachePath = try temporaryPath()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { ["TUIST_DEPENDENCIES_CACHE_MAX_BYTES": "16000000000"] }
        )

        // When
        try await subject.resolve(
            at: path,
            arguments: [
                "--scratch-path", scratchPath.pathString,
                "--cache-path=\(cachePath.pathString)",
                "--config-path", configPath.pathString,
                "--default-registry-url", "https://registry.tuist.dev/api/registry/swift",
                "--package-info-cache-path=\(packageInfoCachePath.pathString)",
                "--disable-sandbox",
                "--force-resolved-versions",
                "--skip-update",
                "--quiet",
                "--replace-scm-with-registry",
            ],
            printOutput: true
        )

        // Then
        XCTAssertEqual(mockCommandRunner.calls, [])
        let request = try XCTUnwrap(swifterPM.resolveRequests.first)
        XCTAssertEqual(request.packageDirectory, URL(fileURLWithPath: path.pathString).standardizedFileURL)
        XCTAssertEqual(request.scratchDirectory, URL(fileURLWithPath: scratchPath.pathString).standardizedFileURL)
        XCTAssertEqual(request.cacheDirectory, URL(fileURLWithPath: cachePath.pathString).standardizedFileURL)
        XCTAssertEqual(request.registryConfigurationPath, URL(fileURLWithPath: configPath.pathString).standardizedFileURL)
        XCTAssertEqual(request.defaultRegistryURL, "https://registry.tuist.dev/api/registry/swift")
        XCTAssertEqual(
            request.packageInfoCacheDirectory,
            URL(fileURLWithPath: packageInfoCachePath.pathString).standardizedFileURL
        )
        XCTAssertTrue(request.disableSandbox)
        XCTAssertEqual(request.cacheMaxBytes, 16_000_000_000)
        XCTAssertTrue(request.forceResolvedVersions)
        XCTAssertTrue(request.skipUpdate)
        XCTAssertTrue(request.quiet)
        XCTAssertEqual(request.scmToRegistryTransformation, .replaceSCMWithRegistry)
        XCTAssertNil(request.cachedDirectoryMaterialization)
    }

    func test_resolve_when_swifterpm_is_disabled_usesSwiftPackageManager() async throws {
        // Given
        let path = try temporaryPath()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { ["TUIST_USE_SWIFTERPM": "0"] }
        )
        mockCommandRunner.succeedCommand([
            "swift",
            "package",
            "--package-path",
            path.pathString,
            "--replace-scm-with-registry",
            "resolve",
        ])

        // When
        try await subject.resolve(
            at: path,
            arguments: ["--replace-scm-with-registry"],
            printOutput: false
        )

        // Then
        XCTAssertTrue(swifterPM.resolveRequests.isEmpty)
    }

    func test_resolve_excludes_configured_manifest_environment_variables() async throws {
        // Given
        let path = try temporaryPath()
        let environment = [
            "TUIST_USE_SWIFTERPM": "0",
            "CI_JOB_ID": "first-job",
            "CI_PIPELINE_ID": "pipeline",
            "RETAINED": "value",
        ]
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { environment }
        )
        mockCommandRunner.succeedCommand([
            "swift",
            "package",
            "--package-path",
            path.pathString,
            "resolve",
        ])

        // When
        try await PackageManifestEnvironment.withConfiguration(
            .init(usesAutomaticProviderDefaults: false, excludedVariablePatterns: ["CI_*"])
        ) {
            try await subject.resolve(at: path, arguments: [], printOutput: false)
        }

        // Then
        XCTAssertEqual(
            mockCommandRunner.env,
            [
                "TUIST_USE_SWIFTERPM": "0",
                "RETAINED": "value",
            ]
        )
    }

    func test_resolve_passes_excluded_manifest_environment_to_swifterpm() async throws {
        // Given
        let path = try temporaryPath()
        let environment = [
            "CI_JOB_ID": "first-job",
            "RETAINED": "value",
        ]
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { environment }
        )

        // When
        try await PackageManifestEnvironment.withConfiguration(
            .init(usesAutomaticProviderDefaults: false, excludedVariablePatterns: ["CI_JOB_ID"])
        ) {
            try await subject.resolve(at: path, arguments: [], printOutput: false)
        }

        // Then
        let request = try XCTUnwrap(swifterPM.resolveRequests.first)
        XCTAssertEqual(request.manifestEnvironment, ["RETAINED": "value"])
    }

    func test_resolve_when_swifterpm_is_enabled_and_packagePathArgument_is_passed_usesIt() async throws {
        // Given
        let path = try temporaryPath()
        let overriddenPath = try temporaryPath()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { [:] }
        )

        // When
        try await subject.resolve(
            at: path,
            arguments: ["--package-path", overriddenPath.pathString],
            printOutput: true
        )

        // Then
        let request = try XCTUnwrap(swifterPM.resolveRequests.first)
        XCTAssertEqual(request.packageDirectory, URL(fileURLWithPath: overriddenPath.pathString).standardizedFileURL)
    }

    func test_resolve_when_swifterpm_is_enabled_and_cached_directory_materialization_argument_is_passed_usesIt()
        async throws
    {
        // Given
        let path = try temporaryPath()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { [:] }
        )

        // When
        try await subject.resolve(
            at: path,
            arguments: ["--cached-directory-materialization", "symlink"],
            printOutput: true
        )

        // Then
        let request = try XCTUnwrap(swifterPM.resolveRequests.first)
        XCTAssertEqual(request.cachedDirectoryMaterialization, .symlink)
    }

    func test_resolve_when_swifterpm_is_enabled_and_printOutput_is_false_setsQuiet() async throws {
        // Given
        let path = try temporaryPath()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { [:] }
        )

        // When
        try await subject.resolve(
            at: path,
            arguments: [],
            printOutput: false
        )

        // Then
        let request = try XCTUnwrap(swifterPM.resolveRequests.first)
        XCTAssertTrue(request.quiet)
    }

    func test_resolve_when_swifterpm_is_enabled_and_unsupportedArgument_is_passed_fails() async throws {
        // Given
        let path = try temporaryPath()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { [:] }
        )

        // When
        do {
            try await subject.resolve(
                at: path,
                arguments: ["--unsupported"],
                printOutput: false
            )
            XCTFail("Expected resolve to fail")
        } catch {
            // Then
        }
    }

    func test_resolve_when_swifterpm_is_enabled_and_deprecatedSwiftPackageManagerArgument_is_passed_succeeds() async throws {
        // Given
        let path = try temporaryPath()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { [:] }
        )

        // When
        try await subject.resolve(
            at: path,
            arguments: ["--disable-prefetching", "--force-resolved-versions"],
            printOutput: false
        )

        // Then
        let request = try XCTUnwrap(swifterPM.resolveRequests.first)
        XCTAssertTrue(request.forceResolvedVersions)
    }

    func test_resolve_when_swifterpm_is_enabled_and_transformArgumentsConflict_fails() async throws {
        // Given
        let path = try temporaryPath()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { [:] }
        )

        // When
        do {
            try await subject.resolve(
                at: path,
                arguments: [
                    "--replace-scm-with-registry",
                    "--use-registry-identity-for-scm",
                ],
                printOutput: false
            )
            XCTFail("Expected resolve to fail")
        } catch {
            // Then
        }
    }

    func test_update_when_swifterpm_is_enabled() async throws {
        // Given
        let path = try temporaryPath()
        let buildPath = try temporaryPath()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { [:] }
        )

        // When
        try await subject.update(
            at: path,
            arguments: [
                "--build-path=\(buildPath.pathString)",
                "--disable-automatic-resolution",
                "--use-registry-identity-for-scm",
            ],
            printOutput: false
        )

        // Then
        XCTAssertEqual(mockCommandRunner.calls, [])
        let request = try XCTUnwrap(swifterPM.updateRequests.first)
        XCTAssertEqual(request.packageDirectory, URL(fileURLWithPath: path.pathString).standardizedFileURL)
        XCTAssertEqual(request.scratchDirectory, URL(fileURLWithPath: buildPath.pathString).standardizedFileURL)
        XCTAssertTrue(request.forceResolvedVersions)
        XCTAssertTrue(request.quiet)
        XCTAssertEqual(request.scmToRegistryTransformation, .useRegistryIdentityForSCM)
        XCTAssertNil(request.cachedDirectoryMaterialization)
    }

    func test_update() async throws {
        // Given
        let path = try temporaryPath()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { ["TUIST_USE_SWIFTERPM": "0"] }
        )
        mockCommandRunner.succeedCommand([
            "swift",
            "package",
            "--package-path",
            path.pathString,
            "--replace-scm-with-registry",
            "update",
        ])

        // When
        try await subject.update(
            at: path,
            arguments: ["--replace-scm-with-registry"],
            printOutput: false
        )
    }

    func test_resolve_when_swifterpm_is_disabled_passesCredentialsOnlyThroughAPrivateNetrcFile() async throws {
        // Given
        let path = try temporaryPath()
        // An empty configuration directory, so no registry the machine has configured applies.
        let configuration = path.appending(component: "configuration").pathString
        // A toolchain with environment credential providers, whatever this machine has installed.
        let bin = path.appending(component: "bin")
        try await fileSystem.makeDirectory(at: bin)
        try await fileSystem.writeText("#!/bin/sh\necho 'Swift version 6.4'\n", at: bin.appending(component: "swift"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: bin.appending(component: "swift").pathString
        )
        let searchPath = "\(bin.pathString):/usr/bin:/bin"
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: {
                [
                    "PATH": searchPath,
                    "TUIST_USE_SWIFTERPM": "0",
                    "SWIFTPM_SOURCE_CONTROL_TOKEN": "s3cret",
                    "SWIFTPM_NETRC_DATA": "machine private.example login me password n3trc",
                ]
            }
        )

        // When
        try await subject.resolve(
            at: path, arguments: ["--config-path", configuration, "--disable-netrc"], printOutput: false
        )

        // Then
        XCTAssertTrue(mockCommandRunner.calls.isEmpty)
        XCTAssertEqual(swifterPM.nativeRuns, [
            .init(
                arguments: ["package", "--package-path", path.pathString, "--config-path", configuration, "--netrc", "resolve"],
                environment: ["PATH": searchPath, "TUIST_USE_SWIFTERPM": "0"],
                netrcFile: "machine api.github.com login token password s3cret\n"
                    + "machine github.com login token password s3cret\n"
                    + "machine private.example login me password n3trc\n"
            ),
        ])
    }

    func test_update_when_swifterpm_is_disabled_and_arguments_are_not_parsable_withholdsTheSourceControlToken() async throws {
        // Given
        let path = try temporaryPath()
        subject = SwiftPackageManagerController(
            fileSystem: fileSystem,
            commandRunner: { self.mockCommandRunner },
            swifterPM: swifterPM,
            environmentVariables: { ["TUIST_USE_SWIFTERPM": "0", "SWIFTPM_SOURCE_CONTROL_TOKEN": "s3cret"] }
        )
        mockCommandRunner.succeedCommand(["swift", "package", "--package-path", path.pathString, "--unsupported", "update"])

        // When
        try await subject.update(at: path, arguments: ["--unsupported"], printOutput: false)

        // Then
        XCTAssertEqual(mockCommandRunner.env, ["TUIST_USE_SWIFTERPM": "0"])
    }

    func test_setToolsVersion_specificVersion() async throws {
        // Given
        let path = try temporaryPath()
        let version = Version("5.4.0")
        mockCommandRunner.succeedCommand([
            "swift",
            "package",
            "--package-path",
            path.pathString,
            "tools-version",
            "--set",
            "5.4",
        ])

        // When
        try await subject.setToolsVersion(at: path, to: version!)
    }

    func test_buildFatReleaseBinary() async throws {
        // Given
        let packagePath = try temporaryPath()
        let product = "my-product"
        let buildPath = try temporaryPath()
        let outputPath = try temporaryPath()

        mockCommandRunner.succeedCommand([
            "swift", "build",
            "--configuration", "release",
            "--disable-sandbox",
            "--package-path", packagePath.pathString,
            "--product", product,
            "--build-path", buildPath.pathString,
            "--triple", "arm64-apple-macosx",
        ])
        mockCommandRunner.succeedCommand([
            "swift", "build",
            "--configuration", "release",
            "--disable-sandbox",
            "--package-path", packagePath.pathString,
            "--product", product,
            "--build-path", buildPath.pathString,
            "--triple", "x86_64-apple-macosx",
        ])

        mockCommandRunner.succeedCommand([
            "lipo", "-create", "-output", outputPath.appending(component: product).pathString,
            buildPath.appending(components: "arm64-apple-macosx", "release", product).pathString,
            buildPath.appending(components: "x86_64-apple-macosx", "release", product).pathString,
        ])

        // When
        try await subject.buildFatReleaseBinary(
            packagePath: packagePath,
            product: product,
            buildPath: buildPath,
            outputPath: outputPath
        )

        // Then
        // Assert that `outputPath` was created
        let outputPathIsFolder = try await fileSystem.exists(outputPath, isDirectory: true)
        XCTAssertTrue(outputPathIsFolder)
    }

    func test_package_registry_login() async throws {
        // Given
        let command = [
            "/usr/bin/swift",
            "package-registry",
            "login",
            URL.test().appending(path: "login").absoluteString,
            "--token",
            "package-token",
            "--no-confirm",
        ]
        mockCommandRunner.succeedCommand(command)

        // When
        try await subject.packageRegistryLogin(
            token: "package-token",
            registryURL: .test()
        )

        // Then
        XCTAssertTrue(mockCommandRunner.called(command))
    }

    func test_package_registry_logout() async throws {
        // Given
        let command = [
            "/usr/bin/swift",
            "package-registry",
            "logout",
            URL.test().appending(path: "logout").absoluteString,
        ]
        mockCommandRunner.succeedCommand(command)

        // When
        try await subject.packageRegistryLogout(
            registryURL: .test()
        )

        // Then
        XCTAssertTrue(mockCommandRunner.called(command))
    }
}
