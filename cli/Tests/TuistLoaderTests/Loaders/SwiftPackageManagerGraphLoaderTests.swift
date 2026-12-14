import FileSystem
import Foundation
import Mockable
import Path
import struct ProjectDescription.Project
import enum ProjectDescription.TargetDependency
import Synchronization
import TestCoverageAttribution
import Testing
import TSCBasic
import TuistConstants
import TuistCore
import TuistNooraTesting
import TuistSupport
import TuistTesting
import XcodeGraph
@testable import TuistLoader

private final class SwiftPackageManagerLockObservation: Sendable {
    private struct State {
        var heldDuringLoadPackage = false
        var loadPackageCallCount = 0
    }

    private let state = Mutex(State())

    var heldDuringLoadPackage: Bool { state.withLock { $0.heldDuringLoadPackage } }
    var loadPackageCallCount: Int { state.withLock { $0.loadPackageCallCount } }

    func record(lockHeld: Bool) {
        state.withLock {
            $0.loadPackageCallCount += 1
            if lockHeld { $0.heldDuringLoadPackage = true }
        }
    }
}

private struct CapturedPackagePrebuilt: Equatable {
    let path: String
    let checkoutPath: String?
    let includePaths: [String]?
}

private final class PackageInfoMapperPrebuiltSpy: PackageInfoMapping, @unchecked Sendable {
    private struct State {
        var mapCallCount = 0
        var capturedPrebuilt: CapturedPackagePrebuilt?
    }

    private let packageIdentity: String
    private let productName: String
    private let state = Mutex(State())

    init(packageIdentity: String, productName: String) {
        self.packageIdentity = packageIdentity
        self.productName = productName
    }

    var mapCallCount: Int {
        state.withLock(\.mapCallCount)
    }

    var capturedPrebuilt: CapturedPackagePrebuilt? {
        state.withLock(\.capturedPrebuilt)
    }

    func resolveExternalDependencies(
        path _: Path.AbsolutePath,
        packagePath _: Path.AbsolutePath?,
        packageInfos _: [String: PackageInfo],
        packageToFolder _: [String: Path.AbsolutePath],
        packageToTargetsToArtifactPaths _: [String: [String: Path.AbsolutePath]],
        packageModuleAliases _: [String: [String: String]],
        packageSettings _: TuistCore.PackageSettings
    ) async throws -> ResolvedExternalDependencies {
        ResolvedExternalDependencies(products: [:], packageProducts: [:])
    }

    func map(
        packageInfo: PackageInfo,
        path _: Path.AbsolutePath,
        packageType: PackageType,
        packageSettings _: TuistCore.PackageSettings,
        packageModuleAliases _: [String: [String: String]],
        packageProducts _: [String: [String: [ProjectDescription.TargetDependency]]],
        graphTargetNames _: Set<String>,
        enabledTraits _: Set<String>
    ) async throws -> ProjectDescription.Project? {
        let capturedPrebuilt: CapturedPackagePrebuilt?
        if case let .external(
            origin: .remote,
            artifactPaths: _,
            packagePrebuilts: packagePrebuilts,
            derivedXCFrameworksPath: _,
            prebuiltTargets: _
        ) = packageType,
            let prebuilt = packagePrebuilts[packageIdentity]?[productName]
        {
            capturedPrebuilt = CapturedPackagePrebuilt(
                path: prebuilt.path.pathString,
                checkoutPath: prebuilt.checkoutPath?.pathString,
                includePaths: prebuilt.includePath?.map(\.pathString)
            )
        } else {
            capturedPrebuilt = nil
        }

        state.withLock {
            $0.mapCallCount += 1
            // Packages map concurrently, and only the one with the prebuilt captures it.
            $0.capturedPrebuilt = $0.capturedPrebuilt ?? capturedPrebuilt
        }

        return ProjectDescription.Project(name: packageInfo.name, targets: [])
    }
}

/// Captures the traits each package is mapped with, so assertions fail with readable values instead of
/// relying on the mocking library's verification reporting.
private final class PackageInfoMapperTraitsSpy: PackageInfoMapping, @unchecked Sendable {
    struct Mapping: Equatable {
        let packageInfoName: String
        let enabledTraits: Set<String>
    }

    private let mappings = Mutex<[Mapping]>([])

    var captured: [Mapping] {
        mappings.withLock { $0 }
    }

    func resolveExternalDependencies(
        path _: Path.AbsolutePath,
        packagePath _: Path.AbsolutePath?,
        packageInfos _: [String: PackageInfo],
        packageToFolder _: [String: Path.AbsolutePath],
        packageToTargetsToArtifactPaths _: [String: [String: Path.AbsolutePath]],
        packageModuleAliases _: [String: [String: String]],
        packageSettings _: TuistCore.PackageSettings
    ) async throws -> ResolvedExternalDependencies {
        ResolvedExternalDependencies(products: [:], packageProducts: [:])
    }

    func map(
        packageInfo: PackageInfo,
        path _: Path.AbsolutePath,
        packageType _: PackageType,
        packageSettings _: TuistCore.PackageSettings,
        packageModuleAliases _: [String: [String: String]],
        packageProducts _: [String: [String: [ProjectDescription.TargetDependency]]],
        graphTargetNames _: Set<String>,
        enabledTraits: Set<String>
    ) async throws -> ProjectDescription.Project? {
        mappings.withLock {
            $0.append(Mapping(packageInfoName: packageInfo.name, enabledTraits: enabledTraits))
        }
        return ProjectDescription.Project(name: packageInfo.name, targets: [])
    }
}

@Suite(.coverageAttribution)
struct SwiftPackageManagerGraphLoaderTests {
    private let swiftPackageManagerController = MockSwiftPackageManagerControlling()
    private let packageInfoMapper = MockPackageInfoMapping()
    private let manifestLoader = MockManifestLoading()
    private let fileSystem = FileSystem()
    private let contentHasher = MockContentHashing()
    private let subject: SwiftPackageManagerGraphLoader

    init() {
        subject = SwiftPackageManagerGraphLoader(
            swiftPackageManagerController: swiftPackageManagerController,
            packageInfoMapper: packageInfoMapper,
            manifestLoader: manifestLoader,
            fileSystem: fileSystem,
            contentHasher: contentHasher
        )

        given(contentHasher)
            .hash(Parameter<[String]>.any)
            .willProduce { $0.joined(separator: "-") }
        given(manifestLoader)
            .loadPackage(at: .any, disableSandbox: .value(true))
            .willReturn(.test())
        given(packageInfoMapper)
            .map(
                packageInfo: .any,
                path: .any,
                packageType: .any,
                packageSettings: .any,
                packageModuleAliases: .any,
                packageProducts: .any,
                graphTargetNames: .any,
                enabledTraits: .any
            )
            .willReturn(.test())
    }

    @Test
    func test_load() async throws {
        try await withMockedDependencies {
            try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
                temporaryDirectory in
                // Given
                let packageSettings = PackageSettings.test()

                let workspacePath = temporaryDirectory.appending(components: [
                    ".build", "workspace-state.json",
                ])
                try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)
                try await fileSystem.writeText(
                    """
                    {
                      "object" : {
                        "artifacts" : [],
                        "dependencies" : [
                          {
                            "basedOn" : null,
                            "packageRef" : {
                              "identity" : "Alamofire.Alamofire",
                              "kind" : "registry",
                              "location" : "Alamofire.Alamofire",
                              "name" : "Alamofire.Alamofire"
                            },
                            "state" : {
                              "name" : "registryDownload",
                              "version" : "5.10.2"
                            },
                            "subpath" : "Alamofire/Alamofire/5.10.2"
                          }
                        ],
                      }
                    }
                    """,
                    at: workspacePath
                )

                try await fileSystem.makeDirectory(
                    at: temporaryDirectory.appending(components: [".build", "Derived"])
                )
                try await fileSystem.touch(
                    temporaryDirectory.appending(components: [
                        ".build", "Derived", "Package.resolved",
                    ])
                )
                try await fileSystem.touch(
                    temporaryDirectory.appending(component: "Package.resolved")
                )

                given(packageInfoMapper)
                    .resolveExternalDependencies(
                        path: .any,
                        packagePath: .any,
                        packageInfos: .any,
                        packageToFolder: .any,
                        packageToTargetsToArtifactPaths: .any,
                        packageModuleAliases: .any,
                        packageSettings: .any
                    )
                    .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

                // When
                let (got, lintingIssues) = try await subject.load(
                    packagePath: temporaryDirectory.appending(component: "Package.swift"),
                    packageSettings: packageSettings,
                    disableSandbox: true
                )

                // Then
                #expect(
                    got.externalProjects.values.map(\.hash) == [
                        "Alamofire.Alamofire-5.10.2",
                    ]
                )
                #expect(
                    lintingIssues.isEmpty
                )
            }
        }
    }

    @Test
    func load_attributesAManifestLoadFailureToTheDependency() async throws {
        struct ManifestFailure: Error, CustomStringConvertible {
            var description: String { "boom" }
        }

        try await withMockedDependencies {
            try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
                temporaryDirectory in
                // Given
                let workspacePath = temporaryDirectory.appending(components: [
                    ".build", "workspace-state.json",
                ])
                try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)
                try await fileSystem.writeText(
                    """
                    {
                      "object" : {
                        "artifacts" : [],
                        "dependencies" : [
                          {
                            "basedOn" : null,
                            "packageRef" : {
                              "identity" : "Alamofire.Alamofire",
                              "kind" : "registry",
                              "location" : "Alamofire.Alamofire",
                              "name" : "Alamofire.Alamofire"
                            },
                            "state" : {
                              "name" : "registryDownload",
                              "version" : "5.10.2"
                            },
                            "subpath" : "Alamofire/Alamofire/5.10.2"
                          }
                        ],
                      }
                    }
                    """,
                    at: workspacePath
                )

                // The dependency's manifest fails to load; the root's still resolves, so a
                // failure attributed to the root would pass the assertion below only by
                // accident. The interesting property is that the error names the dependency
                // and the folder the workspace state pointed at, not the root package.
                let packageFolder = temporaryDirectory.appending(components: [
                    ".build", "registry", "downloads", "Alamofire", "Alamofire", "5.10.2",
                ])
                given(manifestLoader)
                    .loadPackage(at: .any, disableSandbox: .value(true))
                    .willProduce { path, _ in
                        if path == packageFolder { throw ManifestFailure() }
                        return .test()
                    }

                // When / Then
                await #expect(
                    throws: SwiftPackageManagerGraphGeneratorError.packageManifestLoadFailed(
                        name: "Alamofire.Alamofire",
                        path: packageFolder,
                        reason: "boom"
                    )
                ) {
                    try await subject.load(
                        packagePath: temporaryDirectory.appending(component: "Package.swift"),
                        packageSettings: PackageSettings.test(),
                        disableSandbox: true
                    )
                }
            }
        }
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func load_doesNotHoldSwiftPackageManagerLock_whenLoadingManifests() async throws {
        // The Swift package manager scratch-directory lock is acquired by every
        // `swift package` subprocess. Holding the lock around manifest-loading
        // subprocesses deadlocks the parent and child on the same lock file
        // (https://github.com/tuist/tuist/issues/10754).
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let scratchDirectory = temporaryDirectory.appending(component: ".build")

        // Given
        let packageSettings = PackageSettings.test()
        let workspacePath = scratchDirectory.appending(component: "workspace-state.json")
        try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)
        try await fileSystem.writeText(
            #"{ "object" : { "artifacts" : [], "dependencies" : [] } }"#,
            at: workspacePath
        )
        try await fileSystem.makeDirectory(at: scratchDirectory.appending(component: "Derived"))
        try await fileSystem.touch(scratchDirectory.appending(components: "Derived", "Package.resolved"))
        try await fileSystem.touch(temporaryDirectory.appending(component: "Package.resolved"))

        let lockObservation = SwiftPackageManagerLockObservation()
        let manifestLoader = MockManifestLoading()
        given(manifestLoader)
            .loadPackage(at: .any, disableSandbox: .any)
            .willProduce { _, _ in
                let probe = try TSCBasic.FileLock.prepareLock(
                    fileToLock: try TSCBasic.AbsolutePath(validating: scratchDirectory.pathString)
                )
                let lockWasHeld: Bool
                do {
                    try probe.lock(type: .exclusive, blocking: false)
                    probe.unlock()
                    lockWasHeld = false
                } catch {
                    lockWasHeld = true
                }
                lockObservation.record(lockHeld: lockWasHeld)
                return .test()
            }
        let packageInfoMapper = MockPackageInfoMapping()
        given(packageInfoMapper)
            .resolveExternalDependencies(
                path: .any,
                packagePath: .any,
                packageInfos: .any,
                packageToFolder: .any,
                packageToTargetsToArtifactPaths: .any,
                packageModuleAliases: .any,
                packageSettings: .any
            )
            .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))
        let subject = SwiftPackageManagerGraphLoader(
            swiftPackageManagerController: swiftPackageManagerController,
            packageInfoMapper: packageInfoMapper,
            manifestLoader: manifestLoader,
            fileSystem: fileSystem,
            contentHasher: contentHasher
        )

        // When
        _ = try await subject.load(
            packagePath: temporaryDirectory.appending(component: "Package.swift"),
            packageSettings: packageSettings,
            disableSandbox: true
        )

        // Then
        #expect(lockObservation.loadPackageCallCount > 0)
        #expect(lockObservation.heldDuringLoadPackage == false)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func load_when_scratchPathArgumentIsPresent_readsStateFromScratchDirectory() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let scratchDirectory = temporaryDirectory.appending(component: "custom-build")

        // Given
        let packageSettings = PackageSettings.test()

        let workspacePath = scratchDirectory.appending(component: "workspace-state.json")
        try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)
        try await fileSystem.writeText(
            """
            {
              "object" : {
                "artifacts" : [],
                "dependencies" : [
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "Alamofire.Alamofire",
                      "kind" : "registry",
                      "location" : "Alamofire.Alamofire",
                      "name" : "Alamofire.Alamofire"
                    },
                    "state" : {
                      "name" : "registryDownload",
                      "version" : "5.10.2"
                    },
                    "subpath" : "Alamofire/Alamofire/5.10.2"
                  }
                ],
              }
            }
            """,
            at: workspacePath
        )

        try await fileSystem.makeDirectory(at: scratchDirectory.appending(component: "Derived"))
        try await fileSystem.touch(
            scratchDirectory.appending(components: [
                "Derived", "Package.resolved",
            ])
        )
        try await fileSystem.touch(
            temporaryDirectory.appending(component: "Package.resolved")
        )

        given(packageInfoMapper)
            .resolveExternalDependencies(
                path: .any,
                packagePath: .any,
                packageInfos: .any,
                packageToFolder: .any,
                packageToTargetsToArtifactPaths: .any,
                packageModuleAliases: .any,
                packageSettings: .any
            )
            .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

        // When
        let (got, lintingIssues) = try await subject.load(
            packagePath: temporaryDirectory.appending(component: "Package.swift"),
            packageSettings: packageSettings,
            disableSandbox: true,
            swiftPackageManagerArguments: ["--scratch-path", scratchDirectory.pathString]
        )

        // Then
        #expect(
            got.externalProjects.values.map(\.hash) == [
                "Alamofire.Alamofire-5.10.2",
            ]
        )
        #expect(lintingIssues.isEmpty)
        verify(packageInfoMapper)
            .resolveExternalDependencies(
                path: .value(scratchDirectory),
                packagePath: .value(temporaryDirectory),
                packageInfos: .any,
                packageToFolder: .any,
                packageToTargetsToArtifactPaths: .any,
                packageModuleAliases: .any,
                packageSettings: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func load_when_swifterPMPackageInfoCacheIsFresh_usesCachedPackageInfo() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let scratchDirectory = temporaryDirectory.appending(component: ".build")
        let packagePath = temporaryDirectory.appending(component: "Package.swift")
        let dependencyPackagePath = scratchDirectory.appending(
            components: "registry", "downloads", "Alamofire", "Alamofire", "5.10.2"
        )

        try await writeRegistryWorkspaceState(
            scratchDirectory: scratchDirectory,
            dependencySubpath: "Alamofire/Alamofire/5.10.2"
        )
        try await writeSwiftPackageManifest(at: temporaryDirectory)
        try await writeSwiftPackageManifest(at: dependencyPackagePath)
        try await writeSwifterPMPackageInfoCache(
            scratchDirectory: scratchDirectory,
            rootPackagePath: temporaryDirectory,
            dependencyPackagePath: dependencyPackagePath
        )

        given(packageInfoMapper)
            .resolveExternalDependencies(
                path: .any,
                packagePath: .any,
                packageInfos: .any,
                packageToFolder: .any,
                packageToTargetsToArtifactPaths: .any,
                packageModuleAliases: .any,
                packageSettings: .any
            )
            .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

        // When
        _ = try await subject.load(
            packagePath: packagePath,
            packageSettings: .test(),
            disableSandbox: true
        )

        // Then
        verify(manifestLoader)
            .loadPackage(at: .any, disableSandbox: .any)
            .called(0)
        verify(packageInfoMapper)
            .map(
                packageInfo: .value(.alamofire),
                path: .value(dependencyPackagePath),
                packageType: .any,
                packageSettings: .any,
                packageModuleAliases: .any,
                packageProducts: .any,
                graphTargetNames: .any,
                enabledTraits: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func load_when_registryPackageInfoCacheHasNoManifest_usesCachedPackageInfo() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let scratchDirectory = temporaryDirectory.appending(component: ".build")
        let packagePath = temporaryDirectory.appending(component: "Package.swift")
        let dependencyPackagePath = scratchDirectory.appending(
            components: "registry", "downloads", "Alamofire", "Alamofire", "5.10.2"
        )

        try await writeRegistryWorkspaceState(
            scratchDirectory: scratchDirectory,
            dependencySubpath: "Alamofire/Alamofire/5.10.2"
        )
        try await writeSwiftPackageManifest(at: temporaryDirectory)
        try await fileSystem.makeDirectory(at: dependencyPackagePath)
        try await writeSwifterPMPackageInfoCache(
            scratchDirectory: scratchDirectory,
            rootPackagePath: temporaryDirectory,
            dependencyPackagePath: dependencyPackagePath
        )

        given(packageInfoMapper)
            .resolveExternalDependencies(
                path: .any,
                packagePath: .any,
                packageInfos: .any,
                packageToFolder: .any,
                packageToTargetsToArtifactPaths: .any,
                packageModuleAliases: .any,
                packageSettings: .any
            )
            .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

        // When
        _ = try await subject.load(
            packagePath: packagePath,
            packageSettings: .test(),
            disableSandbox: true
        )

        // Then
        verify(manifestLoader)
            .loadPackage(at: .any, disableSandbox: .any)
            .called(0)
        verify(packageInfoMapper)
            .map(
                packageInfo: .value(.alamofire),
                path: .value(dependencyPackagePath),
                packageType: .any,
                packageSettings: .any,
                packageModuleAliases: .any,
                packageProducts: .any,
                graphTargetNames: .any,
                enabledTraits: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func load_when_swifterPMPackageInfoCacheEntryIsStale_fallsBackToManifestLoader() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let scratchDirectory = temporaryDirectory.appending(component: ".build")
        let packagePath = temporaryDirectory.appending(component: "Package.swift")
        let dependencyPackagePath = scratchDirectory.appending(
            components: "registry", "downloads", "Alamofire", "Alamofire", "5.10.2"
        )

        try await writeRegistryWorkspaceState(
            scratchDirectory: scratchDirectory,
            dependencySubpath: "Alamofire/Alamofire/5.10.2"
        )
        try await writeSwiftPackageManifest(at: temporaryDirectory)
        try await writeSwiftPackageManifest(at: dependencyPackagePath)
        let cacheFiles = try await writeSwifterPMPackageInfoCache(
            scratchDirectory: scratchDirectory,
            rootPackagePath: temporaryDirectory,
            dependencyPackagePath: dependencyPackagePath
        )
        try await fileSystem.setFileTimes(
            of: cacheFiles.dependencyPackageInfoPath,
            lastAccessDate: nil,
            lastModificationDate: Date(timeIntervalSince1970: 1)
        )
        try await fileSystem.setFileTimes(
            of: dependencyPackagePath.appending(component: "Package.swift"),
            lastAccessDate: nil,
            lastModificationDate: Date(timeIntervalSince1970: 2)
        )

        given(packageInfoMapper)
            .resolveExternalDependencies(
                path: .any,
                packagePath: .any,
                packageInfos: .any,
                packageToFolder: .any,
                packageToTargetsToArtifactPaths: .any,
                packageModuleAliases: .any,
                packageSettings: .any
            )
            .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

        // When
        _ = try await subject.load(
            packagePath: packagePath,
            packageSettings: .test(),
            disableSandbox: true
        )

        // Then
        verify(manifestLoader)
            .loadPackage(at: .value(temporaryDirectory), disableSandbox: .value(true))
            .called(0)
        verify(manifestLoader)
            .loadPackage(at: .value(dependencyPackagePath), disableSandbox: .value(true))
            .called(1)
    }

    @Test(
        .inTemporaryDirectory,
        .withMockedDependencies(),
        arguments: [
            (cachedRevision: "540318ecedd63d883069ae7f1ed811a2df00b6ac", expectedManifestLoads: 0),
            (cachedRevision: "8f6abcf4c8950e2679d5b2fee4ca284fd7c34886", expectedManifestLoads: 1),
        ]
    )
    func load_when_swifterPMPackageInfoCacheHasSourceControlEntry_usesItOnlyForTheCheckedOutRevision(
        cachedRevision: String,
        expectedManifestLoads: Int
    ) async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let scratchDirectory = temporaryDirectory.appending(component: ".build")
        let packagePath = temporaryDirectory.appending(component: "Package.swift")
        let dependencyPackagePath = scratchDirectory.appending(components: "checkouts", "alamofire")

        try await writeSourceControlWorkspaceState(
            scratchDirectory: scratchDirectory,
            revision: "540318ecedd63d883069ae7f1ed811a2df00b6ac"
        )
        try await writeSwiftPackageManifest(at: temporaryDirectory)
        try await writeSwiftPackageManifest(at: dependencyPackagePath)
        try await writeSwifterPMPackageInfoCache(
            scratchDirectory: scratchDirectory,
            rootPackagePath: temporaryDirectory,
            dependencyPackagePath: dependencyPackagePath,
            dependencyKind: "remoteSourceControl",
            dependencyRevision: cachedRevision
        )

        given(packageInfoMapper)
            .resolveExternalDependencies(
                path: .any,
                packagePath: .any,
                packageInfos: .any,
                packageToFolder: .any,
                packageToTargetsToArtifactPaths: .any,
                packageModuleAliases: .any,
                packageSettings: .any
            )
            .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

        // When
        _ = try await subject.load(
            packagePath: packagePath,
            packageSettings: .test(),
            disableSandbox: true
        )

        // Then
        verify(manifestLoader)
            .loadPackage(at: .value(temporaryDirectory), disableSandbox: .value(true))
            .called(0)
        verify(manifestLoader)
            .loadPackage(at: .value(dependencyPackagePath), disableSandbox: .value(true))
            .called(.exactly(expectedManifestLoads))
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func load_when_swifterPMPackageInfoCacheEntryIsForAnotherRegistryVersion_fallsBackToManifestLoader() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let scratchDirectory = temporaryDirectory.appending(component: ".build")
        let packagePath = temporaryDirectory.appending(component: "Package.swift")
        let dependencyPackagePath = scratchDirectory.appending(
            components: "registry", "downloads", "Alamofire", "Alamofire", "5.10.2"
        )

        try await writeRegistryWorkspaceState(
            scratchDirectory: scratchDirectory,
            dependencySubpath: "Alamofire/Alamofire/5.10.2"
        )
        try await writeSwiftPackageManifest(at: temporaryDirectory)
        try await writeSwiftPackageManifest(at: dependencyPackagePath)
        try await writeSwifterPMPackageInfoCache(
            scratchDirectory: scratchDirectory,
            rootPackagePath: temporaryDirectory,
            dependencyPackagePath: dependencyPackagePath,
            dependencyVersion: "5.9.0"
        )

        given(packageInfoMapper)
            .resolveExternalDependencies(
                path: .any,
                packagePath: .any,
                packageInfos: .any,
                packageToFolder: .any,
                packageToTargetsToArtifactPaths: .any,
                packageModuleAliases: .any,
                packageSettings: .any
            )
            .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

        // When
        _ = try await subject.load(
            packagePath: packagePath,
            packageSettings: .test(),
            disableSandbox: true
        )

        // Then
        verify(manifestLoader)
            .loadPackage(at: .value(dependencyPackagePath), disableSandbox: .value(true))
            .called(1)
    }

    @Test
    func load_when_dependency_via_scm_and_registry() async throws {
        try await withMockedDependencies {
            try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
                temporaryDirectory in
                // Given
                let packageSettings = PackageSettings.test()

                let workspacePath = temporaryDirectory.appending(components: [
                    ".build", "workspace-state.json",
                ])
                try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)
                try await fileSystem.writeText(
                    """
                    {
                      "object" : {
                        "artifacts" : [],
                        "dependencies" : [
                          {
                            "basedOn" : null,
                            "packageRef" : {
                              "identity" : "Alamofire.Alamofire",
                              "kind" : "registry",
                              "location" : "Alamofire.Alamofire",
                              "name" : "Alamofire.Alamofire"
                            },
                            "state" : {
                              "name" : "registryDownload",
                              "version" : "5.10.2"
                            },
                            "subpath" : "Alamofire/Alamofire/5.10.2"
                          },
                          {
                            "basedOn" : null,
                            "packageRef" : {
                              "identity" : "Alamofire",
                              "kind" : "remoteSourceControl",
                              "location" : "https://github.com/Alamofire/Alamofire.git",
                              "name" : "Alamofire"
                            },
                            "state" : {
                              "checkoutState" : {
                                "revision" : "540318ecedd63d883069ae7f1ed811a2df00b6ac",
                                "version" : "2.4.0"
                              },
                              "name" : "sourceControlCheckout"
                            },
                            "subpath" : "alamofire"
                          },
                        ],
                      }
                    }
                    """,
                    at: workspacePath
                )

                try await fileSystem.makeDirectory(
                    at: temporaryDirectory.appending(components: [".build", "Derived"])
                )
                try await fileSystem.touch(
                    temporaryDirectory.appending(components: [
                        ".build", "Derived", "Package.resolved",
                    ])
                )
                try await fileSystem.touch(
                    temporaryDirectory.appending(component: "Package.resolved")
                )

                given(packageInfoMapper)
                    .resolveExternalDependencies(
                        path: .any,
                        packagePath: .any,
                        packageInfos: .any,
                        packageToFolder: .any,
                        packageToTargetsToArtifactPaths: .any,
                        packageModuleAliases: .any,
                        packageSettings: .any
                    )
                    .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

                // When
                let (got, _) = try await subject.load(
                    packagePath: temporaryDirectory.appending(component: "Package.swift"),
                    packageSettings: packageSettings,
                    disableSandbox: true
                )

                // Then
                #expect(
                    got.externalProjects.values.map(\.hash) == [
                        "Alamofire.Alamofire-5.10.2",
                    ]
                )

                verify(packageInfoMapper)
                    .map(
                        packageInfo: .any,
                        path: .any,
                        packageType: .matching { packageType in
                            if case .external(
                                origin: .remote,
                                artifactPaths: _,
                                packagePrebuilts: _,
                                derivedXCFrameworksPath: _,
                                prebuiltTargets: _
                            ) = packageType {
                                return true
                            }
                            return false
                        },
                        packageSettings: .any,
                        packageModuleAliases: .any,
                        packageProducts: .any,
                        graphTargetNames: .any,
                        enabledTraits: .any
                    )
                    .called(1)
            }
        }
    }

    @Test
    func load_when_registry_dependency_uses_default_trait_maps_with_resolved_traits() async throws {
        // Regression test for https://github.com/tuist/tuist/issues/12338: the root manifest refers to
        // the package by its source-control identity ("hummingbird") while SwiftPM resolves it through
        // the registry under a scoped identity ("hummingbird-project.hummingbird"). The call site that
        // maps each package must pass the traits resolved for the canonical destination.
        try await withMockedDependencies {
            try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
                temporaryDirectory in
                // Given
                let packageSettings = PackageSettings.test()

                let rootPackageInfo = PackageInfo.test(
                    name: "RootPackage",
                    dependencies: [
                        PackageDependency(
                            identity: "hummingbird",
                            traits: [PackageDependencyTrait(name: "default")]
                        ),
                    ]
                )
                let registryPackageInfo = PackageInfo.test(
                    name: "hummingbird",
                    traits: [
                        PackageTrait(
                            enabledTraits: ["ConfigurationSupport"],
                            name: "default",
                            description: "The default traits of this package."
                        ),
                        PackageTrait(
                            enabledTraits: [],
                            name: "ConfigurationSupport",
                            description: "Enable support for swift-configuration package."
                        ),
                    ]
                )

                let workspacePath = temporaryDirectory.appending(components: [
                    ".build", "workspace-state.json",
                ])
                try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)
                try await fileSystem.writeText(
                    """
                    {
                      "object" : {
                        "artifacts" : [],
                        "dependencies" : [
                          {
                            "basedOn" : null,
                            "packageRef" : {
                              "identity" : "hummingbird-project.hummingbird",
                              "kind" : "registry",
                              "location" : "hummingbird-project.hummingbird",
                              "name" : "hummingbird"
                            },
                            "state" : {
                              "name" : "registryDownload",
                              "version" : "1.0.0"
                            },
                            "subpath" : "hummingbird-project/hummingbird/1.0.0"
                          }
                        ],
                      }
                    }
                    """,
                    at: workspacePath
                )

                try await fileSystem.makeDirectory(
                    at: temporaryDirectory.appending(components: [".build", "Derived"])
                )
                try await fileSystem.touch(
                    temporaryDirectory.appending(components: [
                        ".build", "Derived", "Package.resolved",
                    ])
                )
                try await fileSystem.touch(
                    temporaryDirectory.appending(component: "Package.resolved")
                )

                let registryPackageFolder = temporaryDirectory.appending(components: [
                    ".build", "registry", "downloads",
                    "hummingbird-project", "hummingbird", "1.0.0",
                ])
                let mapperSpy = PackageInfoMapperTraitsSpy()
                let manifestLoader = MockManifestLoading()
                given(manifestLoader)
                    .loadPackage(at: .any, disableSandbox: .value(true))
                    .willProduce { path, _ in
                        if path == temporaryDirectory { return rootPackageInfo }
                        if path == registryPackageFolder { return registryPackageInfo }
                        return .test()
                    }
                let contentHasher = MockContentHashing()
                given(contentHasher)
                    .hash(Parameter<[String]>.any)
                    .willProduce { $0.joined(separator: "-") }
                let subject = SwiftPackageManagerGraphLoader(
                    swiftPackageManagerController: swiftPackageManagerController,
                    packageInfoMapper: mapperSpy,
                    manifestLoader: manifestLoader,
                    fileSystem: fileSystem,
                    contentHasher: contentHasher
                )

                // When
                let (got, _) = try await subject.load(
                    packagePath: temporaryDirectory.appending(component: "Package.swift"),
                    packageSettings: packageSettings,
                    disableSandbox: true
                )

                // Then
                #expect(got.externalProjects.count == 1)
                #expect(
                    mapperSpy.captured
                        == [
                            PackageInfoMapperTraitsSpy.Mapping(
                                packageInfoName: "hummingbird",
                                enabledTraits: Set(["default", "ConfigurationSupport"])
                            ),
                        ]
                )
            }
        }
    }

    @Test
    func load_when_two_source_control_dependencies_declare_the_same_package_name() async throws {
        // Unrelated packages are free to declare the same name in their manifest, which swifterpm writes to
        // `packageRef.name`. They must not be deduplicated against each other, otherwise the discarded package's
        // products are reported as not being valid configured external dependencies.
        // https://github.com/tuist/tuist/issues/11867
        try await withMockedDependencies {
            try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
                temporaryDirectory in
                // Given
                let packageSettings = PackageSettings.test()

                let workspacePath = temporaryDirectory.appending(components: [
                    ".build", "workspace-state.json",
                ])
                try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)
                try await fileSystem.writeText(
                    """
                    {
                      "object" : {
                        "artifacts" : [],
                        "dependencies" : [
                          {
                            "basedOn" : null,
                            "packageRef" : {
                              "identity" : "Charts",
                              "kind" : "remoteSourceControl",
                              "location" : "https://github.com/danielgindi/Charts.git",
                              "name" : "DGCharts"
                            },
                            "state" : {
                              "checkoutState" : {
                                "revision" : "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                                "version" : "5.1.0"
                              },
                              "name" : "sourceControlCheckout"
                            },
                            "subpath" : "Charts"
                          },
                          {
                            "basedOn" : null,
                            "packageRef" : {
                              "identity" : "Charts-fork",
                              "kind" : "remoteSourceControl",
                              "location" : "https://github.com/acme/Charts-fork.git",
                              "name" : "DGCharts"
                            },
                            "state" : {
                              "checkoutState" : {
                                "revision" : "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                                "version" : "6.0.0"
                              },
                              "name" : "sourceControlCheckout"
                            },
                            "subpath" : "Charts-fork"
                          },
                        ],
                      }
                    }
                    """,
                    at: workspacePath
                )

                try await fileSystem.makeDirectory(
                    at: temporaryDirectory.appending(components: [".build", "Derived"])
                )
                try await fileSystem.touch(
                    temporaryDirectory.appending(components: [
                        ".build", "Derived", "Package.resolved",
                    ])
                )
                try await fileSystem.touch(
                    temporaryDirectory.appending(component: "Package.resolved")
                )

                given(packageInfoMapper)
                    .resolveExternalDependencies(
                        path: .any,
                        packagePath: .any,
                        packageInfos: .any,
                        packageToFolder: .any,
                        packageToTargetsToArtifactPaths: .any,
                        packageModuleAliases: .any,
                        packageSettings: .any
                    )
                    .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

                // When
                let (got, _) = try await subject.load(
                    packagePath: temporaryDirectory.appending(component: "Package.swift"),
                    packageSettings: packageSettings,
                    disableSandbox: true
                )

                // Then: both packages are kept, so both contribute their products.
                #expect(
                    got.externalProjects.values.map(\.hash).compactMap { $0 }.sorted() == [
                        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                        "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                    ]
                )

                let checkoutsFolder = temporaryDirectory.appending(components: [".build", "checkouts"])
                #expect(
                    got.externalProjects.keys.map(\.pathString).sorted() == [
                        checkoutsFolder.appending(component: "Charts").pathString,
                        checkoutsFolder.appending(component: "Charts-fork").pathString,
                    ]
                )

                verify(packageInfoMapper)
                    .resolveExternalDependencies(
                        path: .any,
                        packagePath: .any,
                        packageInfos: .matching { $0.count == 2 },
                        packageToFolder: .matching { $0.count == 2 },
                        packageToTargetsToArtifactPaths: .any,
                        packageModuleAliases: .any,
                        packageSettings: .any
                    )
                    .called(1)
            }
        }
    }

    /// SwiftPM names a prebuilt's directory after the compiler that `swift package resolve` ran with. Its binary modules
    /// only load in that compiler, so when `swift` in `PATH` (swiftly's, for example) isn't the compiler Xcode builds with,
    /// the package keeps its source products instead of failing the build with "found incompatible module".
    /// When Xcode's compiler version can't be read, the prebuilts are kept, as before the check. So are those of SwiftPM
    /// 6.1, whose directories only carry the language version, not the compiler's.
    ///
    /// The prebuilt is one archive that also holds swift-syntax's test support, so a package-wide `-ObjC` or
    /// `-all_load` makes every macro load it and fail to link against XCTest. Those packages keep their source products.
    @Test(.withMockedSwiftVersionProvider, arguments: [
        ("swiftlang-6.4.0.34.1-macosx27.2-MacroSupport", "6.4.0.34.1", Settings.default, true),
        ("swift-6.3.2-RELEASE-macos_universal-MacroSupport", "6.4.0.34.1", Settings.default, false),
        ("swiftlang-6.4.0.3-macosx27.2-MacroSupport", "6.4.0.34.1", Settings.default, false),
        ("swiftlang-6.4.0.34.1-macosx27.2-MacroSupport", "6.4.0.3", Settings.default, false),
        ("swift-6.3.2-RELEASE-macos_universal-MacroSupport", nil, Settings.default, true),
        ("6.1-MacroSupport-macos_aarch64", "6.1.2.1.2", Settings.default, true),
        (
            "swiftlang-6.4.0.34.1-macosx27.2-MacroSupport", "6.4.0.34.1",
            Settings(base: ["OTHER_LDFLAGS": ["$(inherited)", "-ObjC"]], configurations: [.debug: nil, .release: nil]),
            false
        ),
        (
            "swiftlang-6.4.0.34.1-macosx27.2-MacroSupport", "6.4.0.34.1",
            Settings(configurations: [.debug: nil, .release: Configuration(settings: ["OTHER_LDFLAGS": "-lz -all_load"])]),
            false
        ),
        (
            "swiftlang-6.4.0.34.1-macosx27.2-MacroSupport", "6.4.0.34.1",
            Settings(base: ["OTHER_LDFLAGS": ["-lz"], "OTHER_SWIFT_FLAGS": "-ObjC"], configurations: [.debug: nil]),
            true
        ),
    ] as [(String, String?, Settings, Bool)])
    func load_whenWorkspaceStateContainsPrebuilts_sanitizesPathsAndPassesPackagePrebuiltsToMapper(
        prebuiltDirectoryName: String,
        xcodeSwiftlangVersion: String?,
        baseSettings: Settings,
        isPrebuiltLinked: Bool
    ) async throws {
        try await withMockedDependencies {
            try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) { temporaryDirectory in
                // Given
                let swiftVersionProvider = try #require(SwiftVersionProvider.mocked)
                if let xcodeSwiftlangVersion {
                    given(swiftVersionProvider).swiftlangVersion().willReturn(xcodeSwiftlangVersion)
                } else {
                    given(swiftVersionProvider).swiftlangVersion().willThrow(
                        NSError(domain: "SwiftVersionProvider", code: 1)
                    )
                }
                let packageSettings = PackageSettings.test(baseSettings: baseSettings)
                let workspacePath = temporaryDirectory.appending(components: [
                    ".build", "workspace-state.json",
                ])
                let prebuiltPath = temporaryDirectory.appending(components: [
                    ".build", "prebuilts", "swift-syntax", "601.0.0", prebuiltDirectoryName,
                ])
                let checkoutPath = temporaryDirectory.appending(components: [
                    ".build", "checkouts", "swift-syntax",
                ])
                let expectedPrebuiltPath = prebuiltPath.pathString
                let expectedCheckoutPath = checkoutPath.pathString

                try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)
                try await fileSystem.writeText(
                    """
                    {
                      "object" : {
                        "artifacts" : [],
                        "dependencies" : [
                          {
                            "basedOn" : null,
                            "packageRef" : {
                              "identity" : "swift-syntax",
                              "kind" : "remoteSourceControl",
                              "location" : "https://github.com/swiftlang/swift-syntax.git",
                              "name" : "swift-syntax"
                            },
                            "state" : {
                              "checkoutState" : {
                                "revision" : "revision",
                                "version" : "601.0.0"
                              },
                              "name" : "sourceControlCheckout"
                            },
                            "subpath" : "swift-syntax"
                          }
                        ],
                        "prebuilts" : [
                          {
                            "identity" : "swift-syntax",
                            "version" : "601.0.0",
                            "libraryName" : "SwiftSyntax",
                            "path" : "\(prebuiltPath.pathString)\\u0000",
                            "checkoutPath" : "\(checkoutPath.pathString)\\u0000",
                            "products" : ["SwiftSyntax"],
                            "includePath" : ["Sources/_SwiftSyntaxCShims/include\\u0000"],
                            "cModules" : ["_SwiftSyntaxCShims"]
                          }
                        ]
                      }
                    }
                    """,
                    at: workspacePath
                )

                try await fileSystem.makeDirectory(
                    at: temporaryDirectory.appending(components: [".build", "Derived"])
                )
                try await fileSystem.touch(
                    temporaryDirectory.appending(components: [
                        ".build", "Derived", "Package.resolved",
                    ])
                )
                try await fileSystem.touch(
                    temporaryDirectory.appending(component: "Package.resolved")
                )

                let swiftPackageManagerController = MockSwiftPackageManagerControlling()
                let manifestLoader = MockManifestLoading()
                given(manifestLoader)
                    .loadPackage(at: .any, disableSandbox: .value(true))
                    .willReturn(.test())
                let contentHasher = MockContentHashing()
                given(contentHasher)
                    .hash(Parameter<[String]>.any)
                    .willProduce { $0.joined(separator: "-") }
                let packageInfoMapper = PackageInfoMapperPrebuiltSpy(
                    packageIdentity: "swift-syntax",
                    productName: "SwiftSyntax"
                )
                let expectedPrebuilt = CapturedPackagePrebuilt(
                    path: expectedPrebuiltPath,
                    checkoutPath: expectedCheckoutPath,
                    includePaths: ["Sources/_SwiftSyntaxCShims/include"]
                )
                let subject = SwiftPackageManagerGraphLoader(
                    swiftPackageManagerController: swiftPackageManagerController,
                    packageInfoMapper: packageInfoMapper,
                    manifestLoader: manifestLoader,
                    fileSystem: fileSystem,
                    contentHasher: contentHasher
                )

                // When
                _ = try await subject.load(
                    packagePath: temporaryDirectory.appending(component: "Package.swift"),
                    packageSettings: packageSettings,
                    disableSandbox: true
                )

                // Then
                #expect(packageInfoMapper.mapCallCount == 1)
                #expect(packageInfoMapper.capturedPrebuilt == (isPrebuiltLinked ? expectedPrebuilt : nil))
            }
        }
    }

    /// `/var` is a symlink to `/private/var`, so a temporary directory has two spellings, and workspace states can record
    /// either: SwiftPM keeps the spelling it's given, while some paths, such as local binary targets, are real paths. Tuist
    /// relativizes paths lexically, so a local package or prebuilt spelled differently from the checkouts directory gets
    /// a relative path that crosses the symlink, which clang resolves to a directory that doesn't exist.
    @Test(
        .withMockedSwiftVersionProvider,
        .enabled(
            if: ["/var/", "/private/var/"].contains { NSTemporaryDirectory().hasPrefix($0) },
            "Temporary directories need a /var and a /private/var spelling"
        ),
        arguments: [true, false]
    )
    func load_whenWorkspaceStateSpellsVarDifferently_spellsPathsLikeTheScratchDirectory(
        scratchDirectoryIsRealPath: Bool
    ) async throws {
        try await withMockedDependencies {
            try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) { temporaryDirectory in
                // Given
                let swiftVersionProvider = try #require(SwiftVersionProvider.mocked)
                given(swiftVersionProvider).swiftlangVersion().willReturn("6.4.0.34.1")
                let realPath = temporaryDirectory.pathString.hasPrefix("/var/")
                    ? "/private\(temporaryDirectory.pathString)" : temporaryDirectory.pathString
                try #require(realPath.hasPrefix("/private/var/"))
                let symlinkPath = String(realPath.dropFirst("/private".count))
                let projectDirectory = try Path.AbsolutePath(validating: scratchDirectoryIsRealPath ? realPath : symlinkPath)
                let recordedDirectory = scratchDirectoryIsRealPath ? symlinkPath : realPath
                let prebuiltSubpath = ".build/prebuilts/swift-syntax/601.0.0/swiftlang-6.4.0.34.1-macosx27.2-MacroSupport"
                let workspacePath = projectDirectory.appending(components: [".build", "workspace-state.json"])
                try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)
                try await fileSystem.writeText(
                    """
                    {
                      "object" : {
                        "artifacts" : [],
                        "dependencies" : [
                          {
                            "basedOn" : null,
                            "packageRef" : {
                              "identity" : "swift-syntax",
                              "kind" : "remoteSourceControl",
                              "location" : "https://github.com/swiftlang/swift-syntax.git",
                              "name" : "swift-syntax"
                            },
                            "state" : {
                              "checkoutState" : {
                                "revision" : "revision",
                                "version" : "601.0.0"
                              },
                              "name" : "sourceControlCheckout"
                            },
                            "subpath" : "swift-syntax"
                          },
                          {
                            "basedOn" : null,
                            "packageRef" : {
                              "identity" : "highlighting",
                              "kind" : "fileSystem",
                              "location" : "\(recordedDirectory)/Highlighting",
                              "name" : "Highlighting"
                            },
                            "state" : {
                              "name" : "fileSystem",
                              "path" : "\(recordedDirectory)/Highlighting"
                            },
                            "subpath" : "highlighting"
                          }
                        ],
                        "prebuilts" : [
                          {
                            "identity" : "swift-syntax",
                            "version" : "601.0.0",
                            "libraryName" : "MacroSupport",
                            "path" : "\(recordedDirectory)/\(prebuiltSubpath)",
                            "checkoutPath" : "\(recordedDirectory)/.build/checkouts/swift-syntax",
                            "products" : ["SwiftSyntax"],
                            "includePath" : ["Sources/_SwiftSyntaxCShims/include"],
                            "cModules" : ["_SwiftSyntaxCShims"]
                          }
                        ]
                      }
                    }
                    """,
                    at: workspacePath
                )
                try await fileSystem.makeDirectory(at: projectDirectory.appending(components: [".build", "Derived"]))
                try await fileSystem.touch(projectDirectory.appending(components: [".build", "Derived", "Package.resolved"]))
                try await fileSystem.touch(projectDirectory.appending(component: "Package.resolved"))

                let manifestLoader = MockManifestLoading()
                given(manifestLoader)
                    .loadPackage(at: .any, disableSandbox: .value(true))
                    .willReturn(.test())
                let contentHasher = MockContentHashing()
                given(contentHasher)
                    .hash(Parameter<[String]>.any)
                    .willProduce { $0.joined(separator: "-") }
                let packageInfoMapper = PackageInfoMapperPrebuiltSpy(
                    packageIdentity: "swift-syntax",
                    productName: "SwiftSyntax"
                )
                let subject = SwiftPackageManagerGraphLoader(
                    swiftPackageManagerController: MockSwiftPackageManagerControlling(),
                    packageInfoMapper: packageInfoMapper,
                    manifestLoader: manifestLoader,
                    fileSystem: fileSystem,
                    contentHasher: contentHasher
                )

                // When
                let (got, _) = try await subject.load(
                    packagePath: projectDirectory.appending(component: "Package.swift"),
                    packageSettings: .test(),
                    disableSandbox: true
                )

                // Then
                #expect(
                    got.externalProjects.keys.map(\.pathString).sorted() == [
                        projectDirectory.appending(components: ".build", "checkouts", "swift-syntax").pathString,
                        projectDirectory.appending(component: "Highlighting").pathString,
                    ].sorted()
                )
                #expect(
                    packageInfoMapper.capturedPrebuilt == CapturedPackagePrebuilt(
                        path: projectDirectory.appending(try Path.RelativePath(validating: prebuiltSubpath)).pathString,
                        checkoutPath: projectDirectory.appending(components: ".build", "checkouts", "swift-syntax").pathString,
                        includePaths: ["Sources/_SwiftSyntaxCShims/include"]
                    )
                )
            }
        }
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func load_whenWorkspaceStatePathsAreRelativeToScratchDirectory_resolvesAgainstScratchDir() async throws {
        // Regression: swifterpm now emits paths in workspace-state.json relative to the
        // scratch directory so a cached `.build/` stays portable across hosts. The loader
        // must anchor those relative strings against scratchDirectory when resolving.
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        let packageSettings = PackageSettings.test()
        let workspacePath = temporaryDirectory.appending(components: [
            ".build", "workspace-state.json",
        ])
        try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)

        let localPackagePath = temporaryDirectory.appending(component: "LocalDep")
        try await fileSystem.makeDirectory(at: localPackagePath)

        let scratchDirectory = temporaryDirectory.appending(component: ".build")
        let expectedArtifactPath = scratchDirectory.appending(
            try RelativePath(validating: "swifterpm/artifacts/foo/Foo/Foo.xcframework")
        )

        // packageRef.path and state.path are written by swifterpm as
        // `localPackagePath.relative(to: scratchDirectory)` (= "../LocalDep" when
        // scratch is `<temp>/.build`). artifact.path is "swifterpm/artifacts/...".
        try await fileSystem.writeText(
            """
            {
              "object" : {
                "artifacts" : [
                  {
                    "kind" : { "xcframework" : {} },
                    "packageRef" : {
                      "identity" : "foo",
                      "kind" : "remoteSourceControl",
                      "location" : "https://github.com/example/foo.git",
                      "name" : "foo"
                    },
                    "path" : "swifterpm/artifacts/foo/Foo/Foo.xcframework",
                    "source" : {
                      "checksum" : "deadbeef",
                      "type" : "remote",
                      "url" : "https://example.com/Foo.zip"
                    },
                    "targetName" : "Foo"
                  }
                ],
                "dependencies" : [
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "foo",
                      "kind" : "remoteSourceControl",
                      "location" : "https://github.com/example/foo.git",
                      "name" : "foo"
                    },
                    "state" : {
                      "checkoutState" : {
                        "revision" : "abcdef1234567890",
                        "version" : "1.0.0"
                      },
                      "name" : "sourceControlCheckout"
                    },
                    "subpath" : "foo"
                  },
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "local-dep",
                      "kind" : "fileSystem",
                      "path" : "../LocalDep",
                      "name" : "LocalDep"
                    },
                    "state" : {
                      "name" : "fileSystem",
                      "path" : "../LocalDep"
                    },
                    "subpath" : "local-dep"
                  }
                ]
              }
            }
            """,
            at: workspacePath
        )

        try await fileSystem.makeDirectory(
            at: temporaryDirectory.appending(components: [".build", "Derived"])
        )
        try await fileSystem.touch(
            temporaryDirectory.appending(components: [".build", "Derived", "Package.resolved"])
        )
        try await fileSystem.touch(
            temporaryDirectory.appending(component: "Package.resolved")
        )

        given(packageInfoMapper)
            .resolveExternalDependencies(
                path: .any,
                packagePath: .any,
                packageInfos: .any,
                packageToFolder: .any,
                packageToTargetsToArtifactPaths: .any,
                packageModuleAliases: .any,
                packageSettings: .any
            )
            .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

        // When
        _ = try await subject.load(
            packagePath: temporaryDirectory.appending(component: "Package.swift"),
            packageSettings: packageSettings,
            disableSandbox: true
        )

        // Then: artifact paths arrive at the mapper resolved against scratchDirectory.
        let expectedDerivedXCFrameworksPath = temporaryDirectory.appending(
            components: ".build",
            Constants.DerivedDirectory.dependenciesDerivedDirectory,
            Constants.DerivedDirectory.dependenciesXCFrameworkDirectory
        )
        verify(packageInfoMapper)
            .map(
                packageInfo: .any,
                path: .any,
                packageType: .matching { packageType in
                    guard case let .external(
                        origin: _,
                        artifactPaths: artifactPaths,
                        packagePrebuilts: _,
                        derivedXCFrameworksPath: derivedXCFrameworksPath,
                        prebuiltTargets: _
                    ) = packageType
                    else { return false }
                    return artifactPaths["Foo"] == expectedArtifactPath
                        && derivedXCFrameworksPath == expectedDerivedXCFrameworksPath
                },
                packageSettings: .any,
                packageModuleAliases: .any,
                packageProducts: .any,
                graphTargetNames: .any,
                enabledTraits: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func load_when_dependency_via_local_registry_and_scm() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given
        let packageSettings = PackageSettings.test()

        let workspacePath = temporaryDirectory.appending(components: [
            ".build", "workspace-state.json",
        ])
        try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)

        let localPackagePath = temporaryDirectory.appending(component: "Alamofire")
        try await fileSystem.makeDirectory(at: localPackagePath)

        try await fileSystem.writeText(
            """
            {
              "object" : {
                "artifacts" : [],
                "dependencies" : [
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "Alamofire.Alamofire",
                      "kind" : "registry",
                      "location" : "Alamofire.Alamofire",
                      "name" : "Alamofire.Alamofire"
                    },
                    "state" : {
                      "name" : "registryDownload",
                      "version" : "5.10.2"
                    },
                    "subpath" : "Alamofire/Alamofire/5.10.2"
                  },
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "Alamofire",
                      "kind" : "remoteSourceControl",
                      "location" : "https://github.com/Alamofire/Alamofire.git",
                      "name" : "Alamofire"
                    },
                    "state" : {
                      "checkoutState" : {
                        "revision" : "540318ecedd63d883069ae7f1ed811a2df00b6ac",
                        "version" : "2.4.0"
                      },
                      "name" : "sourceControlCheckout"
                    },
                    "subpath" : "alamofire"
                  },
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "Alamofire",
                      "kind" : "fileSystem",
                      "path" : "\(localPackagePath.pathString)",
                      "name" : "Alamofire"
                    },
                    "state" : {
                      "name" : "fileSystem",
                      "path" : "\(localPackagePath.pathString)"
                    },
                    "subpath" : "Alamofire"
                  },
                ],
              }
            }
            """,
            at: workspacePath
        )

        try await fileSystem.makeDirectory(
            at: temporaryDirectory.appending(components: [".build", "Derived"])
        )
        try await fileSystem.touch(
            temporaryDirectory.appending(components: [
                ".build", "Derived", "Package.resolved",
            ])
        )
        try await fileSystem.touch(
            temporaryDirectory.appending(component: "Package.resolved")
        )

        given(packageInfoMapper)
            .resolveExternalDependencies(
                path: .any,
                packagePath: .any,
                packageInfos: .any,
                packageToFolder: .any,
                packageToTargetsToArtifactPaths: .any,
                packageModuleAliases: .any,
                packageSettings: .any
            )
            .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

        // When
        let (got, _) = try await subject.load(
            packagePath: temporaryDirectory.appending(component: "Package.swift"),
            packageSettings: packageSettings,
            disableSandbox: true
        )

        // Then
        #expect(
            got.externalProjects.values.map(\.hash) == [nil]
        )

        verify(packageInfoMapper)
            .map(
                packageInfo: .any,
                path: .any,
                packageType: .matching { packageType in
                    if case .external(
                        origin: .local,
                        artifactPaths: _,
                        packagePrebuilts: _,
                        derivedXCFrameworksPath: _,
                        prebuiltTargets: _
                    ) = packageType {
                        return true
                    }
                    return false
                },
                packageSettings: .any,
                packageModuleAliases: .any,
                packageProducts: .any,
                graphTargetNames: .any,
                enabledTraits: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func load_when_dependency_via_local_and_registry_case_insensitive() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given
        let packageSettings = PackageSettings.test()

        let workspacePath = temporaryDirectory.appending(components: [
            ".build", "workspace-state.json",
        ])
        try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)

        let localPackagePath = temporaryDirectory.appending(component: "Alamofire")
        try await fileSystem.makeDirectory(at: localPackagePath)

        try await fileSystem.writeText(
            """
            {
              "object" : {
                "artifacts" : [],
                "dependencies" : [
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "alamofire.alamofire",
                      "kind" : "registry",
                      "location" : "alamofire.alamofire",
                      "name" : "alamofire.alamofire"
                    },
                    "state" : {
                      "name" : "registryDownload",
                      "version" : "5.10.2"
                    },
                    "subpath" : "alamofire/alamofire/5.10.2"
                  },
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "Alamofire",
                      "kind" : "fileSystem",
                      "path" : "\(localPackagePath.pathString)",
                      "name" : "Alamofire"
                    },
                    "state" : {
                      "name" : "fileSystem",
                      "path" : "\(localPackagePath.pathString)"
                    },
                    "subpath" : "Alamofire"
                  },
                ],
              }
            }
            """,
            at: workspacePath
        )

        try await fileSystem.makeDirectory(
            at: temporaryDirectory.appending(components: [".build", "Derived"])
        )
        try await fileSystem.touch(
            temporaryDirectory.appending(components: [
                ".build", "Derived", "Package.resolved",
            ])
        )
        try await fileSystem.touch(
            temporaryDirectory.appending(component: "Package.resolved")
        )

        given(packageInfoMapper)
            .resolveExternalDependencies(
                path: .any,
                packagePath: .any,
                packageInfos: .any,
                packageToFolder: .any,
                packageToTargetsToArtifactPaths: .any,
                packageModuleAliases: .any,
                packageSettings: .any
            )
            .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

        // When
        let (got, _) = try await subject.load(
            packagePath: temporaryDirectory.appending(component: "Package.swift"),
            packageSettings: packageSettings,
            disableSandbox: true
        )

        // Then
        #expect(
            got.externalProjects.values.map(\.hash) == [nil]
        )
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func load_when_local_package_directory_name_differs_from_the_registry_package_it_overrides() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given
        let workspacePath = temporaryDirectory.appending(components: [
            ".build", "workspace-state.json",
        ])
        try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)

        let localPackagePath = temporaryDirectory.appending(component: "ios-DesignSystem")
        try await fileSystem.makeDirectory(at: localPackagePath)

        try await fileSystem.writeText(
            """
            {
              "object" : {
                "artifacts" : [],
                "dependencies" : [
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "ios-designsystem",
                      "kind" : "fileSystem",
                      "location" : "\(localPackagePath.pathString)",
                      "name" : "DesignSystem"
                    },
                    "state" : {
                      "name" : "fileSystem",
                      "path" : "\(localPackagePath.pathString)"
                    },
                    "subpath" : "ios-designsystem"
                  },
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "acme.Consumer",
                      "kind" : "registry",
                      "location" : "acme.Consumer",
                      "name" : "acme.Consumer"
                    },
                    "state" : {
                      "name" : "registryDownload",
                      "version" : "1.0.0"
                    },
                    "subpath" : "acme/Consumer/1.0.0"
                  },
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "acme.DesignSystem",
                      "kind" : "registry",
                      "location" : "acme.DesignSystem",
                      "name" : "acme.DesignSystem"
                    },
                    "state" : {
                      "name" : "registryDownload",
                      "version" : "1.0.0"
                    },
                    "subpath" : "acme/DesignSystem/1.0.0"
                  }
                ],
              }
            }
            """,
            at: workspacePath
        )

        let manifestLoader = MockManifestLoading()
        given(manifestLoader)
            .loadPackage(at: .any, disableSandbox: .value(true))
            .willProduce { path, _ in
                path.basename == "ios-DesignSystem" ? .test(name: "DesignSystem") : .test()
            }
        let subject = SwiftPackageManagerGraphLoader(
            swiftPackageManagerController: swiftPackageManagerController,
            packageInfoMapper: packageInfoMapper,
            manifestLoader: manifestLoader,
            fileSystem: fileSystem,
            contentHasher: contentHasher
        )
        given(packageInfoMapper)
            .resolveExternalDependencies(
                path: .any,
                packagePath: .any,
                packageInfos: .any,
                packageToFolder: .any,
                packageToTargetsToArtifactPaths: .any,
                packageModuleAliases: .any,
                packageSettings: .any
            )
            .willReturn(ResolvedExternalDependencies(products: [:], packageProducts: [:]))

        // When
        let (got, _) = try await subject.load(
            packagePath: temporaryDirectory.appending(component: "Package.swift"),
            packageSettings: PackageSettings.test(),
            disableSandbox: true
        )

        // Then: the local package replaces the registry package it overrides, while unrelated registry packages stay.
        // Paths are compared by their trailing components since the temporary directory can resolve through `/private`.
        #expect(
            Set(got.externalProjects.keys.map { $0.pathString.split(separator: "/").suffix(2).joined(separator: "/") }) ==
                ["Consumer/1.0.0", "\(temporaryDirectory.basename)/ios-DesignSystem"]
        )
    }

    private func writeRegistryWorkspaceState(
        scratchDirectory: Path.AbsolutePath,
        dependencySubpath: String
    ) async throws {
        let workspacePath = scratchDirectory.appending(component: "workspace-state.json")
        try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)
        try await fileSystem.writeText(
            """
            {
              "object" : {
                "artifacts" : [],
                "dependencies" : [
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "Alamofire.Alamofire",
                      "kind" : "registry",
                      "location" : "Alamofire.Alamofire",
                      "name" : "Alamofire.Alamofire"
                    },
                    "state" : {
                      "name" : "registryDownload",
                      "version" : "5.10.2"
                    },
                    "subpath" : "\(dependencySubpath)"
                  }
                ]
              }
            }
            """,
            at: workspacePath
        )
    }

    private func writeSourceControlWorkspaceState(
        scratchDirectory: Path.AbsolutePath,
        revision: String
    ) async throws {
        let workspacePath = scratchDirectory.appending(component: "workspace-state.json")
        try await fileSystem.makeDirectory(at: workspacePath.parentDirectory)
        try await fileSystem.writeText(
            """
            {
              "object" : {
                "artifacts" : [],
                "dependencies" : [
                  {
                    "basedOn" : null,
                    "packageRef" : {
                      "identity" : "alamofire",
                      "kind" : "remoteSourceControl",
                      "location" : "https://github.com/Alamofire/Alamofire.git",
                      "name" : "Alamofire"
                    },
                    "state" : {
                      "checkoutState" : {
                        "revision" : "\(revision)",
                        "version" : "5.10.2"
                      },
                      "name" : "sourceControlCheckout"
                    },
                    "subpath" : "alamofire"
                  }
                ]
              }
            }
            """,
            at: workspacePath
        )
    }

    private func writeSwiftPackageManifest(at packagePath: Path.AbsolutePath) async throws {
        if try await !fileSystem.exists(packagePath, isDirectory: true) {
            try await fileSystem.makeDirectory(at: packagePath)
        }
        try await fileSystem.writeText(
            """
            // swift-tools-version: 5.9
            import PackageDescription

            let package = Package(name: "\(packagePath.basename)")
            """,
            at: packagePath.appending(component: "Package.swift")
        )
    }

    private struct SwifterPMPackageInfoCacheFiles {
        let dependencyPackageInfoPath: Path.AbsolutePath
    }

    @discardableResult
    private func writeSwifterPMPackageInfoCache(
        scratchDirectory: Path.AbsolutePath,
        rootPackagePath: Path.AbsolutePath,
        dependencyPackagePath: Path.AbsolutePath,
        dependencyKind: String = "registry",
        dependencyVersion: String? = "5.10.2",
        dependencyRevision: String? = nil
    ) async throws -> SwifterPMPackageInfoCacheFiles {
        let cacheDirectory = scratchDirectory.appending(components: "swifterpm", "package-info")
        let packagesCacheDirectory = cacheDirectory.appending(component: "packages")
        let rootPackageInfoPath = cacheDirectory.appending(component: "root.json")
        let dependencyPackageInfoPath = packagesCacheDirectory.appending(component: "Alamofire.Alamofire-5.10.2.json")

        try await fileSystem.makeDirectory(at: scratchDirectory.appending(component: "swifterpm"))
        try await fileSystem.makeDirectory(at: cacheDirectory)
        try await fileSystem.makeDirectory(at: packagesCacheDirectory)
        try await fileSystem.writeText(PackageInfo.testJSON, at: rootPackageInfoPath)
        try await fileSystem.writeText(PackageInfo.alamofireJSON, at: dependencyPackageInfoPath)
        try await fileSystem.writeText(
            """
            {
              "schema_version" : 1,
              "generated_at_unix" : 1,
              "root" : {
                "identity" : "root",
                "kind" : "root",
                "location" : "\(rootPackagePath.pathString)",
                "revision" : null,
                "version" : null,
                "package_path" : "\(rootPackagePath.pathString)",
                "package_info_path" : "\(rootPackageInfoPath.pathString)"
              },
              "packages" : [
                {
                  "identity" : "Alamofire.Alamofire",
                  "kind" : "\(dependencyKind)",
                  "location" : "Alamofire.Alamofire",
                  "revision" : \(jsonString(dependencyRevision)),
                  "version" : \(jsonString(dependencyVersion)),
                  "package_path" : "\(dependencyPackagePath.pathString)",
                  "package_info_path" : "\(dependencyPackageInfoPath.pathString)"
                }
              ]
            }
            """,
            at: cacheDirectory.appending(component: "index.json")
        )

        return SwifterPMPackageInfoCacheFiles(dependencyPackageInfoPath: dependencyPackageInfoPath)
    }

    private func jsonString(_ value: String?) -> String {
        value.map { "\"\($0)\"" } ?? "null"
    }
}
