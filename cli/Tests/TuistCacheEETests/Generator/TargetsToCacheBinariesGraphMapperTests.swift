import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import Synchronization
import TestCoverageAttribution
import Testing
import TuistCache
import TuistConfig
import TuistCore
import TuistHasher
import TuistServer
import XcodeGraph
import XCTest
@testable import TuistCacheEE
@testable import TuistTesting

final class TargetsToCacheBinariesGraphMapperTests: TuistUnitTestCase {
    private var cacheStorage: MockCacheStoring!
    private var cacheGraphContentHasher: MockCacheGraphContentHashing!
    private var cacheGraphMutator: MockCacheGraphMutating!
    private var subject: TargetsToCacheBinariesGraphMapper!
    private var config: Tuist!
    private var debuggingMetadataReader: MockCachedModuleDebuggingMetadataReading!

    override func setUp() {
        super.setUp()
        config = .test()
        cacheStorage = MockCacheStoring()
        cacheGraphContentHasher = MockCacheGraphContentHashing()
        cacheGraphMutator = .init()
        debuggingMetadataReader = MockCachedModuleDebuggingMetadataReading()
        given(debuggingMetadataReader).sourceMappings(artifact: .any, target: .any).willReturn([])
        subject = TargetsToCacheBinariesGraphMapper(
            config: config,
            cacheGraphContentHasher: cacheGraphContentHasher,
            decider: CacheProfileTargetReplacementDecider(profile: .allPossible, exceptions: []),
            configuration: "Debug",
            cacheGraphMutator: cacheGraphMutator,
            cacheStorage: cacheStorage,
            debuggingMetadataReader: debuggingMetadataReader
        )
    }

    override func tearDown() {
        config = nil
        debuggingMetadataReader = nil
        cacheStorage = nil
        cacheGraphContentHasher = nil
        cacheGraphMutator = nil
        subject = nil
        super.tearDown()
    }

    func test_map_when_sources_are_tests() async throws {
        let path = try temporaryPath()

        // Given
        let cFramework = Target.test(name: "C", platform: .iOS, product: .framework)
        let cHash = "C"

        let bFramework = Target.test(name: "B", platform: .iOS, product: .framework)
        let bHash = "B"
        let bXCFrameworkPath = path.appending(component: "B.xcframework")

        let bUnitTests = Target.test(name: "BTests", platform: .iOS, product: .unitTests)
        let cUnitTests = Target.test(name: "CTests", platform: .iOS, product: .unitTests)
        let project = Project.test(path: path, targets: [
            bFramework,
            bUnitTests,
            cFramework,
            cUnitTests,
        ])
        let cGraphTarget = GraphTarget(path: path, target: cFramework, project: project)
        let bGraphTarget = GraphTarget(path: path, target: bFramework, project: project)

        let inputGraph = Graph.test(
            name: "input",
            projects: [path: project],
            dependencies: [
                .target(name: bUnitTests.name, path: path): [
                    .target(name: bFramework.name, path: bGraphTarget.path),
                ],
                .target(name: cUnitTests.name, path: path): [
                    .target(name: cFramework.name, path: cGraphTarget.path),
                ],
            ]
        )
        let outputGraph = Graph.test(
            name: "output",
            projects: inputGraph.projects,
            dependencies: inputGraph.dependencies
        )

        let contentHashes: [GraphTarget: TargetContentHash] = [
            cGraphTarget: .test(hash: cHash),
            bGraphTarget: .test(hash: bHash),
        ]
        given(cacheGraphContentHasher)
            .contentHashes(
                for: .any,
                configuration: .any,
                defaultConfiguration: .any,
                excludedTargets: .any,
                destination: .any,
                coverage: .any
            )
            .willReturn(contentHashes)

        let cachePath = try temporaryPath()
        given(cacheStorage).fetch(
            .value(
                Set([
                    CacheStorableItem(name: "B", hash: bHash),
                    CacheStorableItem(name: "C", hash: cHash),
                ])
            ), cacheCategory: .value(.binaries)
        ).willReturn([
            .test(name: "B", hash: bHash): cachePath.appending(component: "B"),
            .test(name: "C", hash: cHash): cachePath.appending(component: "C"),
        ])

        given(cacheStorage).fetch(
            .value(
                Set([
                    CacheStorableItem(name: "B", hash: bHash),
                    CacheStorableItem(name: "C", hash: cHash),
                ])
            ), cacheCategory: .value(.binaries)
        ).willReturn([
            .test(name: "B", hash: bHash): bXCFrameworkPath,
        ])

        given(cacheGraphMutator)
            .map(
                graph: .any,
                precompiledArtifacts: .any,
                sources: .any,
                keepSourceTargets: .value(
                    config.project.generatedProject?.cacheOptions.keepSourceTargets ?? false
                )
            )
            .willReturn(outputGraph)

        // When
        let (got, _, gotEnvironment) = try await subject.map(
            graph: inputGraph, environment: MapperEnvironment()
        )

        // Then
        XCTAssertEqual(
            got,
            outputGraph
        )
        XCTAssertEqual(
            gotEnvironment.initialGraphWithSources,
            inputGraph
        )
    }

    func test_map_recordsTheHashOfEachSubstitutedMacro() async throws {
        let path = try temporaryPath()
        let macro = Target.test(name: "MyMacros", platform: .macOS, product: .macro)
        let framework = Target.test(name: "Framework", platform: .iOS, product: .framework)
        let project = Project.test(path: path, targets: [macro, framework])
        let macroGraphTarget = GraphTarget.test(path: path, target: macro, project: project)
        let frameworkGraphTarget = GraphTarget.test(path: path, target: framework, project: project)
        subject = TargetsToCacheBinariesGraphMapper(
            config: config,
            cacheGraphContentHasher: cacheGraphContentHasher,
            decider: CacheProfileTargetReplacementDecider(profile: .allPossible, exceptions: []),
            configuration: "Debug",
            cacheGraphMutator: cacheGraphMutator,
            cacheStorage: cacheStorage
        )
        let graph = Graph.test(projects: [path: project], dependencies: [
            .target(name: framework.name, path: path): [.target(name: macro.name, path: path)],
            .target(name: macro.name, path: path): [],
        ])
        given(cacheGraphContentHasher)
            .contentHashes(
                for: .any,
                configuration: .any,
                defaultConfiguration: .any,
                excludedTargets: .any,
                destination: .any,
                coverage: .any
            )
            .willReturn([macroGraphTarget: .test(hash: "macro-hash"), frameworkGraphTarget: .test(hash: "framework-hash")])
        let macroPath = path.appending(components: "Binaries", "a1b2", "MyMacros.macro")
        given(cacheStorage).fetch(.any, cacheCategory: .value(.binaries)).willReturn([
            .test(name: "MyMacros", hash: "macro-hash"): macroPath,
        ])
        given(cacheGraphMutator)
            .map(graph: .any, precompiledArtifacts: .any, sources: .any, keepSourceTargets: .any)
            .willReturn(graph)

        let (_, _, environment) = try await subject.map(graph: graph, environment: MapperEnvironment())

        XCTAssertEqual(environment.cachedMacroHashes, [macroPath: "macro-hash"])
    }

    func test_map_when_all_binaries_are_fetched_successfully() async throws {
        let path = try temporaryPath()
        let project = Project.test(path: path)

        // Given
        subject = TargetsToCacheBinariesGraphMapper(
            config: config,
            cacheGraphContentHasher: cacheGraphContentHasher,
            decider: CacheProfileTargetReplacementDecider(profile: .allPossible, exceptions: []),
            configuration: "Debug",
            cacheGraphMutator: cacheGraphMutator,
            cacheStorage: cacheStorage
        )
        let cFramework = Target.test(name: "C", platform: .iOS, product: .framework)
        let cGraphTarget = GraphTarget.test(path: path, target: cFramework)
        let cXCFrameworkPath = path.appending(component: "C.xcframework")
        let cHash = "C"

        let bFramework = Target.test(name: "B", platform: .iOS, product: .framework)
        let bGraphTarget = GraphTarget.test(path: path, target: bFramework)
        let bHash = "B"
        let bXCFrameworkPath = path.appending(component: "B.xcframework")

        let app = Target.test(name: "App", platform: .iOS, product: .app)
        let appGraphTarget = GraphTarget.test(path: path, target: app)
        let appHash = "App"

        let inputGraph = Graph.test(
            name: "input",
            projects: [path: project],
            dependencies: [
                .target(name: bFramework.name, path: bGraphTarget.path): [
                    .target(name: cFramework.name, path: cGraphTarget.path),
                ],
                .target(name: app.name, path: appGraphTarget.path): [
                    .target(name: bFramework.name, path: bGraphTarget.path),
                ],
            ]
        )
        let outputGraph = Graph.test(
            name: "output",
            projects: inputGraph.projects,
            dependencies: inputGraph.dependencies
        )

        let contentHashes: [GraphTarget: TargetContentHash] = [
            cGraphTarget: .test(hash: cHash),
            bGraphTarget: .test(hash: bHash),
            appGraphTarget: .test(hash: appHash),
        ]
        given(cacheGraphContentHasher)
            .contentHashes(
                for: .any,
                configuration: .any,
                defaultConfiguration: .any,
                excludedTargets: .any,
                destination: .any,
                coverage: .any
            )
            .willReturn(contentHashes)
        let cachePath = try temporaryPath()
        given(cacheStorage).fetch(
            .value(
                Set([
                    CacheStorableItem(name: "B", hash: bHash),
                    CacheStorableItem(name: "C", hash: cHash),
                ])
            ), cacheCategory: .value(.binaries)
        ).willReturn([
            .test(name: "B", hash: bHash): cachePath.appending(component: "B"),
            .test(name: "C", hash: cHash): cachePath.appending(component: "C"),
        ])
        given(cacheStorage).fetch(
            .value(
                Set([
                    CacheStorableItem(name: "B", hash: bHash),
                ])
            ), cacheCategory: .value(.binaries)
        ).willReturn([
            .test(name: "B", hash: bHash): bXCFrameworkPath,
            .test(name: "C", hash: bHash): cXCFrameworkPath,
        ])
        given(cacheGraphMutator)
            .map(
                graph: .any,
                precompiledArtifacts: .any,
                sources: .any,
                keepSourceTargets: .value(
                    config.project.generatedProject?.cacheOptions.keepSourceTargets ?? false
                )
            )
            .willReturn(outputGraph)
        given(cacheStorage).fetch(.any, cacheCategory: .value(.binaries)).willReturn([:])

        // When
        let (got, _, _) = try await subject.map(graph: inputGraph, environment: MapperEnvironment())

        // Then
        XCTAssertEqual(
            got,
            outputGraph
        )
    }

    func test_map_when_library_binaries_are_fetched_successfully() async throws {
        let path = try temporaryPath()

        // Given
        let staticLibrary = Target.test(name: "StaticLibrary", platform: .iOS, product: .staticLibrary)
        let dynamicLibrary = Target.test(name: "DynamicLibrary", platform: .iOS, product: .dynamicLibrary)
        let app = Target.test(name: "App", platform: .iOS, product: .app)
        let project = Project.test(path: path, targets: [app, staticLibrary, dynamicLibrary])
        let staticLibraryGraphTarget = GraphTarget(
            path: path,
            target: project.targets["StaticLibrary"]!,
            project: project
        )
        let dynamicLibraryGraphTarget = GraphTarget(
            path: path,
            target: project.targets["DynamicLibrary"]!,
            project: project
        )
        let staticLibraryHash = "StaticLibrary"
        let dynamicLibraryHash = "DynamicLibrary"
        let staticLibraryXCFrameworkPath = path.appending(component: "StaticLibrary.xcframework")
        let dynamicLibraryXCFrameworkPath = path.appending(component: "DynamicLibrary.xcframework")
        let inputGraph = Graph.test(
            name: "input",
            projects: [path: project],
            dependencies: [
                .target(name: app.name, path: path): [
                    .target(name: staticLibrary.name, path: path),
                    .target(name: dynamicLibrary.name, path: path),
                ],
            ]
        )
        let outputGraph = Graph.test(
            name: "output",
            projects: inputGraph.projects,
            dependencies: inputGraph.dependencies
        )

        given(cacheGraphContentHasher)
            .contentHashes(
                for: .any,
                configuration: .any,
                defaultConfiguration: .any,
                excludedTargets: .any,
                destination: .any,
                coverage: .any
            )
            .willReturn([
                staticLibraryGraphTarget: .test(hash: staticLibraryHash),
                dynamicLibraryGraphTarget: .test(hash: dynamicLibraryHash),
            ])
        given(cacheStorage).fetch(
            .value(
                Set([
                    CacheStorableItem(name: "StaticLibrary", hash: staticLibraryHash),
                    CacheStorableItem(name: "DynamicLibrary", hash: dynamicLibraryHash),
                ])
            ),
            cacheCategory: .value(.binaries)
        ).willReturn([
            .test(name: "StaticLibrary", hash: staticLibraryHash): staticLibraryXCFrameworkPath,
            .test(name: "DynamicLibrary", hash: dynamicLibraryHash): dynamicLibraryXCFrameworkPath,
        ])
        given(cacheGraphMutator)
            .map(
                graph: .value(inputGraph),
                precompiledArtifacts: .value([
                    staticLibraryGraphTarget: staticLibraryXCFrameworkPath,
                    dynamicLibraryGraphTarget: dynamicLibraryXCFrameworkPath,
                ]),
                sources: .any,
                keepSourceTargets: .value(
                    config.project.generatedProject?.cacheOptions.keepSourceTargets ?? false
                )
            )
            .willReturn(outputGraph)

        // When
        let (got, _, _) = try await subject.map(graph: inputGraph, environment: MapperEnvironment())

        // Then
        XCTAssertEqual(got, outputGraph)
    }

    func test_map_hashes_preserved_sources_graph_and_scopes_hashes_to_current_graph() async throws {
        let path = try temporaryPath()

        // Given
        subject = TargetsToCacheBinariesGraphMapper(
            config: config,
            cacheGraphContentHasher: cacheGraphContentHasher,
            decider: CacheProfileTargetReplacementDecider(profile: .allPossible, exceptions: [.named("Focused")]),
            configuration: "Debug",
            cacheGraphMutator: cacheGraphMutator,
            cacheStorage: cacheStorage
        )

        let focusedTarget = Target.test(name: "Focused", platform: .iOS, product: .app)
        let currentDependency = Target.test(name: "Dependency", platform: .iOS, product: .framework)
        let currentProject = Project.test(path: path, targets: [focusedTarget, currentDependency])
        let currentDependencyGraphTarget = GraphTarget(path: path, target: currentDependency, project: currentProject)
        let currentGraph = Graph.test(
            name: "current",
            projects: [path: currentProject],
            dependencies: [
                .target(name: focusedTarget.name, path: path): [
                    .target(name: currentDependency.name, path: path),
                ],
            ]
        )

        let preservedDependency = Target.test(
            name: "Dependency",
            platform: .iOS,
            product: .framework,
            dependencies: [.target(name: "Other")]
        )
        let otherTarget = Target.test(name: "Other", platform: .iOS, product: .framework)
        let preservedProject = Project.test(path: path, targets: [focusedTarget, preservedDependency, otherTarget])
        let preservedDependencyGraphTarget = GraphTarget(path: path, target: preservedDependency, project: preservedProject)
        let otherGraphTarget = GraphTarget(path: path, target: otherTarget, project: preservedProject)
        let preservedGraph = Graph.test(
            name: "preserved",
            projects: [path: preservedProject],
            dependencies: [
                .target(name: focusedTarget.name, path: path): [
                    .target(name: preservedDependency.name, path: path),
                ],
                .target(name: preservedDependency.name, path: path): [
                    .target(name: otherTarget.name, path: path),
                ],
            ]
        )

        let contentHashes: [GraphTarget: TargetContentHash] = [
            preservedDependencyGraphTarget: .test(hash: "dependency-hash"),
            otherGraphTarget: .test(hash: "other-hash"),
        ]
        given(cacheGraphContentHasher)
            .contentHashes(
                for: .value(preservedGraph),
                configuration: .any,
                defaultConfiguration: .any,
                excludedTargets: .any,
                destination: .any,
                coverage: .any
            )
            .willReturn(contentHashes)

        let dependencyArtifactPath = try temporaryPath()
        given(cacheStorage).fetch(
            .value(
                Set([
                    CacheStorableItem(name: "Dependency", hash: "dependency-hash"),
                ])
            ), cacheCategory: .value(.binaries)
        ).willReturn([
            .test(name: "Dependency", hash: "dependency-hash"): dependencyArtifactPath,
        ])

        let outputGraph = Graph.test(name: "output", projects: currentGraph.projects, dependencies: currentGraph.dependencies)
        given(cacheGraphMutator)
            .map(
                graph: .value(currentGraph),
                precompiledArtifacts: .value([currentDependencyGraphTarget: dependencyArtifactPath]),
                sources: .any,
                keepSourceTargets: .value(
                    config.project.generatedProject?.cacheOptions.keepSourceTargets ?? false
                )
            )
            .willReturn(outputGraph)

        var environment = MapperEnvironment()
        environment.initialGraphWithSources = preservedGraph

        // When
        let (got, _, gotEnvironment) = try await subject.map(graph: currentGraph, environment: environment)

        // Then
        XCTAssertEqual(got, outputGraph)
        XCTAssertEqual(gotEnvironment.initialGraphWithSources, preservedGraph)
    }

    /// Targets from the same package have the same hash as instead of hashing the targets individually, we use the package
    /// reference hash.
    func test_map_when_all_package_binaries_are_fetched_successfully() async throws {
        let path = try temporaryPath()
        let project = Project.test(path: path)

        // Given
        subject = TargetsToCacheBinariesGraphMapper(
            config: config,
            cacheGraphContentHasher: cacheGraphContentHasher,
            decider: CacheProfileTargetReplacementDecider(profile: .allPossible, exceptions: []),
            configuration: "Debug",
            cacheGraphMutator: cacheGraphMutator,
            cacheStorage: cacheStorage
        )
        let cFramework = Target.test(name: "C", platform: .iOS, product: .framework)
        let cGraphTarget = GraphTarget.test(path: path, target: cFramework)
        let cXCFrameworkPath = path.appending(component: "C.xcframework")
        let packageHash = "package-hash"

        let bFramework = Target.test(name: "B", platform: .iOS, product: .framework)
        let bGraphTarget = GraphTarget.test(path: path, target: bFramework)
        let bXCFrameworkPath = path.appending(component: "B.xcframework")

        let app = Target.test(name: "App", platform: .iOS, product: .app)
        let appGraphTarget = GraphTarget.test(path: path, target: app)
        let appHash = "App"

        let inputGraph = Graph.test(
            name: "input",
            projects: [path: project],
            dependencies: [
                .target(name: bFramework.name, path: bGraphTarget.path): [
                    .target(name: cFramework.name, path: cGraphTarget.path),
                ],
                .target(name: app.name, path: appGraphTarget.path): [
                    .target(name: bFramework.name, path: bGraphTarget.path),
                ],
            ]
        )
        let outputGraph = Graph.test(
            name: "output",
            projects: inputGraph.projects,
            dependencies: inputGraph.dependencies
        )

        let contentHashes: [GraphTarget: TargetContentHash] = [
            cGraphTarget: .test(hash: packageHash),
            bGraphTarget: .test(hash: packageHash),
            appGraphTarget: .test(hash: appHash),
        ]
        given(cacheGraphContentHasher)
            .contentHashes(
                for: .any,
                configuration: .any,
                defaultConfiguration: .any,
                excludedTargets: .any,
                destination: .any,
                coverage: .any
            )
            .willReturn(contentHashes)
        let cachePath = try temporaryPath()
        given(cacheStorage).fetch(
            .value(
                Set([
                    CacheStorableItem(name: "B", hash: packageHash),
                    CacheStorableItem(name: "C", hash: packageHash),
                ])
            ), cacheCategory: .value(.binaries)
        ).willReturn([
            .test(name: "B", hash: packageHash): cachePath.appending(component: "B"),
            .test(name: "C", hash: packageHash): cachePath.appending(component: "C"),
        ])
        given(cacheStorage).fetch(
            .value(
                Set([
                    CacheStorableItem(name: "B", hash: packageHash),
                ])
            ), cacheCategory: .value(.binaries)
        ).willReturn([
            .test(name: "B", hash: packageHash): bXCFrameworkPath,
            .test(name: "C", hash: packageHash): cXCFrameworkPath,
        ])
        given(cacheGraphMutator)
            .map(
                graph: .any,
                precompiledArtifacts: .any,
                sources: .any,
                keepSourceTargets: .value(
                    config.project.generatedProject?.cacheOptions.keepSourceTargets ?? false
                )
            )
            .willReturn(outputGraph)
        let bBinaryPath = try temporaryPath().appending(component: "B-Binary")
        let cBinaryPath = try temporaryPath().appending(component: "C-Binary")
        given(cacheStorage).fetch(
            .any,
            cacheCategory: .value(.binaries)
        ).willReturn(
            [
                .test(name: "B", hash: "package-hash"): bBinaryPath,
                .test(name: "C", hash: "package-hash"): cBinaryPath,
            ]
        )

        // When
        let (got, _, _) = try await subject.map(graph: inputGraph, environment: MapperEnvironment())

        // Then
        XCTAssertEqual(
            got,
            outputGraph
        )
    }

    func test_map_forwards_correct_artifactType_to_hasher() async throws {
        // Given
        let path = try temporaryPath()
        let project = Project.test(path: path)

        subject = TargetsToCacheBinariesGraphMapper(
            config: config,
            cacheGraphContentHasher: cacheGraphContentHasher,
            decider: CacheProfileTargetReplacementDecider(profile: .allPossible, exceptions: []),
            configuration: "Debug",
            cacheGraphMutator: cacheGraphMutator,
            cacheStorage: cacheStorage
        )

        let cFramework = Target.test(name: "C", platform: .iOS, product: .framework)
        let cGraphTarget = GraphTarget.test(path: path, target: cFramework)

        let bFramework = Target.test(name: "B", platform: .iOS, product: .framework)
        let bGraphTarget = GraphTarget.test(path: path, target: bFramework)

        let app = Target.test(name: "App", platform: .iOS, product: .app)
        let appGraphTarget = GraphTarget.test(path: path, target: app)

        let inputGraph = Graph.test(
            name: "input",
            projects: [path: project],
            dependencies: [
                .target(name: bFramework.name, path: bGraphTarget.path): [
                    .target(name: cFramework.name, path: cGraphTarget.path),
                ],
                .target(name: app.name, path: appGraphTarget.path): [
                    .target(name: bFramework.name, path: bGraphTarget.path),
                ],
            ]
        )
        let outputGraph = Graph.test(
            name: "output",
            projects: inputGraph.projects,
            dependencies: inputGraph.dependencies
        )
        given(cacheGraphMutator)
            .map(
                graph: .any,
                precompiledArtifacts: .any,
                sources: .any,
                keepSourceTargets: .value(
                    config.project.generatedProject?.cacheOptions.keepSourceTargets ?? false
                )
            )
            .willReturn(outputGraph)

        given(cacheGraphContentHasher)
            .contentHashes(
                for: .any,
                configuration: .value("Debug"),
                defaultConfiguration: .any,
                excludedTargets: .any,
                destination: .any,
                coverage: .any
            )
            .willReturn([:])
        given(cacheStorage).fetch(.any, cacheCategory: .value(.binaries)).willReturn([:])

        // When / Then
        _ = try await subject.map(graph: inputGraph, environment: MapperEnvironment())
    }

    func test_map_when_excluded_targets_are_passed() async throws {
        let path = try temporaryPath()

        // Given
        subject = TargetsToCacheBinariesGraphMapper(
            config: config,
            cacheGraphContentHasher: cacheGraphContentHasher,
            decider: CacheProfileTargetReplacementDecider(profile: .allPossible, exceptions: []),
            configuration: "Debug",
            cacheGraphMutator: cacheGraphMutator,
            cacheStorage: cacheStorage
        )

        let bFramework = Target.test(name: "B", platform: .iOS, product: .framework)
        let bGraphTarget = GraphTarget.test(path: path, target: bFramework)

        let cFramework = Target.test(name: "C", platform: .iOS, product: .framework)
        let cGraphTarget = GraphTarget.test(path: path, target: cFramework)

        let app = Target.test(name: "App", platform: .iOS, product: .app)
        let project = Project.test(path: path, targets: [app])

        let inputGraph = Graph.test(
            name: "input",
            projects: [path: project],
            dependencies: [
                .target(name: bFramework.name, path: bGraphTarget.path): [],
                .target(name: cFramework.name, path: cGraphTarget.path): [],
            ]
        )
        let outputGraph = Graph.test(
            name: "output",
            projects: inputGraph.projects,
            dependencies: inputGraph.dependencies
        )
        given(cacheGraphMutator)
            .map(
                graph: .any,
                precompiledArtifacts: .any,
                sources: .any,
                keepSourceTargets: .value(
                    config.project.generatedProject?.cacheOptions.keepSourceTargets ?? false
                )
            )
            .willReturn(outputGraph)

        given(cacheGraphContentHasher)
            .contentHashes(
                for: .any,
                configuration: .any,
                defaultConfiguration: .any,
                excludedTargets: .value(["App"]),
                destination: .any,
                coverage: .any
            )
            .willReturn([:])
        given(cacheStorage).fetch(.any, cacheCategory: .value(.binaries)).willReturn([:])

        // When / Then
        _ = try await subject.map(graph: inputGraph, environment: MapperEnvironment())
    }

    func test_map_returns_early_when_graph_has_no_targets() async throws {
        // Given
        let inputGraph = Graph.test(name: "empty")

        // When
        let (got, sideEffects, gotEnvironment) = try await subject.map(
            graph: inputGraph, environment: MapperEnvironment()
        )

        // Then
        XCTAssertEqual(got, inputGraph)
        XCTAssertTrue(sideEffects.isEmpty)
        XCTAssertEqual(gotEnvironment.initialGraphWithSources, inputGraph)
    }

    func test_map_stores_subhashes_in_run_metadata_storage() async throws {
        let path = try temporaryPath()
        let runMetadataStorage = RunMetadataStorage()

        try await RunMetadataStorage.$current.withValue(runMetadataStorage) {
            // Given
            let cFramework = Target.test(name: "C", platform: .iOS, product: .framework)
            let cHash = "C-hash"
            let cSubhashes = TargetContentHashSubhashes.test(
                sources: "c-sources",
                dependencies: "c-deps"
            )

            let bFramework = Target.test(name: "B", platform: .iOS, product: .framework)
            let bHash = "B-hash"
            let bSubhashes = TargetContentHashSubhashes.test(
                sources: "b-sources",
                resources: "b-resources"
            )

            let app = Target.test(name: "App", platform: .iOS, product: .app)
            let project = Project.test(path: path, targets: [app, bFramework, cFramework])
            let cGraphTarget = GraphTarget(path: path, target: cFramework, project: project)
            let bGraphTarget = GraphTarget(path: path, target: bFramework, project: project)
            let appGraphTarget = GraphTarget(path: path, target: app, project: project)

            let inputGraph = Graph.test(
                name: "input",
                projects: [path: project],
                dependencies: [
                    .target(name: bFramework.name, path: bGraphTarget.path): [
                        .target(name: cFramework.name, path: cGraphTarget.path),
                    ],
                    .target(name: app.name, path: appGraphTarget.path): [
                        .target(name: bFramework.name, path: bGraphTarget.path),
                    ],
                ]
            )
            let outputGraph = Graph.test(
                name: "output",
                projects: inputGraph.projects,
                dependencies: inputGraph.dependencies
            )

            let contentHashes: [GraphTarget: TargetContentHash] = [
                cGraphTarget: .test(hash: cHash, subhashes: cSubhashes),
                bGraphTarget: .test(hash: bHash, subhashes: bSubhashes),
            ]
            given(cacheGraphContentHasher)
                .contentHashes(
                    for: .any,
                    configuration: .any,
                    defaultConfiguration: .any,
                    excludedTargets: .any,
                    destination: .any,
                    coverage: .any
                )
                .willReturn(contentHashes)
            given(cacheStorage).fetch(.any, cacheCategory: .value(.binaries)).willReturn([:])
            given(cacheGraphMutator)
                .map(
                    graph: .any,
                    precompiledArtifacts: .any,
                    sources: .any,
                    keepSourceTargets: .value(
                        config.project.generatedProject?.cacheOptions.keepSourceTargets ?? false
                    )
                )
                .willReturn(outputGraph)

            // When
            _ = try await subject.map(graph: inputGraph, environment: MapperEnvironment())

            // Then
            let storedSubhashes = await runMetadataStorage.targetContentHashSubhashes
            XCTAssertEqual(storedSubhashes[cHash], cSubhashes)
            XCTAssertEqual(storedSubhashes[bHash], bSubhashes)
        }
    }
}

@Suite(.coverageAttribution) struct TargetsToCacheBinariesGraphMapperPrecomputedHashesTests {
    private let cacheStorage = MockCacheStoring()
    private let cacheGraphContentHasher = MockCacheGraphContentHashing()
    private let cacheGraphMutator = MockCacheGraphMutating()
    private let config = Tuist.test()

    private func subject(
        exceptions: Set<TargetQuery>,
        precomputedTargetHashes: [TargetReference: TargetContentHash]
    ) -> TargetsToCacheBinariesGraphMapper {
        let debuggingMetadataReader = MockCachedModuleDebuggingMetadataReading()
        given(debuggingMetadataReader).sourceMappings(artifact: .any, target: .any).willReturn([])
        return TargetsToCacheBinariesGraphMapper(
            config: config,
            cacheGraphContentHasher: cacheGraphContentHasher,
            decider: CacheProfileTargetReplacementDecider(profile: .allPossible, exceptions: exceptions),
            configuration: "Debug",
            cacheGraphMutator: cacheGraphMutator,
            cacheStorage: cacheStorage,
            precomputedTargetHashes: precomputedTargetHashes,
            debuggingMetadataReader: debuggingMetadataReader
        )
    }

    /// `B` depends on `C`, and both are cacheable frameworks.
    private func graphs(at path: AbsolutePath) -> (input: Graph, output: Graph, b: GraphTarget, c: GraphTarget) {
        let cFramework = Target.test(name: "C", platform: .iOS, product: .framework)
        let bFramework = Target.test(name: "B", platform: .iOS, product: .framework)
        let project = Project.test(path: path, targets: [bFramework, cFramework])
        let input = Graph.test(
            name: "input",
            projects: [path: project],
            dependencies: [
                .target(name: "B", path: path): [.target(name: "C", path: path)],
            ]
        )
        return (
            input: input,
            output: Graph.test(name: "output", projects: input.projects, dependencies: input.dependencies),
            b: GraphTarget(path: path, target: bFramework, project: project),
            c: GraphTarget(path: path, target: cFramework, project: project)
        )
    }

    @Test(.inTemporaryDirectory) func map_asksTheHasherForTheRunsCoverageVariant() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let subject = TargetsToCacheBinariesGraphMapper(
            config: config,
            cacheGraphContentHasher: cacheGraphContentHasher,
            decider: CacheProfileTargetReplacementDecider(profile: .allPossible, exceptions: []),
            configuration: "Debug",
            cacheGraphMutator: cacheGraphMutator,
            cacheStorage: cacheStorage,
            coverage: .on
        )
        let framework = Target.test(name: "Framework", platform: .iOS, product: .framework)
        let project = Project.test(path: path, targets: [framework])
        let graph = Graph.test(name: "input", projects: [path: project])
        given(cacheGraphContentHasher)
            .contentHashes(
                for: .any, configuration: .any, defaultConfiguration: .any, excludedTargets: .any, destination: .any,
                coverage: .any
            )
            .willReturn([:])
        given(cacheStorage).fetch(.any, cacheCategory: .any).willReturn([:])
        given(cacheGraphMutator)
            .map(graph: .any, precompiledArtifacts: .any, sources: .any, keepSourceTargets: .any)
            .willReturn(graph)

        _ = try await subject.map(graph: graph, environment: MapperEnvironment())

        verify(cacheGraphContentHasher)
            .contentHashes(
                for: .any, configuration: .value("Debug"), defaultConfiguration: .any, excludedTargets: .any, destination: .any,
                coverage: .value(.on)
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory) func map_reusesPrecomputedHashes_insteadOfHashingTheGraph() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let graphs = graphs(at: path)
        let bXCFrameworkPath = path.appending(component: "B.xcframework")
        let cXCFrameworkPath = path.appending(component: "C.xcframework")

        given(cacheStorage).fetch(
            .value(
                Set([
                    CacheStorableItem(name: "B", hash: "B"),
                    CacheStorableItem(name: "C", hash: "C"),
                ])
            ), cacheCategory: .value(.binaries)
        ).willReturn([
            .test(name: "B", hash: "B"): bXCFrameworkPath,
            .test(name: "C", hash: "C"): cXCFrameworkPath,
        ])
        given(cacheGraphMutator)
            .map(graph: .any, precompiledArtifacts: .any, sources: .any, keepSourceTargets: .any)
            .willReturn(graphs.output)

        // When
        let (got, _, _) = try await subject(
            exceptions: [],
            precomputedTargetHashes: [
                TargetReference(projectPath: path, name: "B"): .test(hash: "B"),
                TargetReference(projectPath: path, name: "C"): .test(hash: "C"),
            ]
        ).map(graph: graphs.input, environment: MapperEnvironment())

        // Then
        #expect(got == graphs.output)
        verify(cacheGraphContentHasher)
            .contentHashes(
                for: .any,
                configuration: .any,
                defaultConfiguration: .any,
                excludedTargets: .any,
                destination: .any,
                coverage: .any
            )
            .called(0)
        verify(cacheGraphMutator)
            .map(
                graph: .any,
                precompiledArtifacts: .value([
                    graphs.b: bXCFrameworkPath,
                    graphs.c: cXCFrameworkPath,
                ]),
                sources: .any,
                keepSourceTargets: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory) func map_doesNotReusePrecomputedHashes_ofSourceTargets() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let graphs = graphs(at: path)
        let cXCFrameworkPath = path.appending(component: "C.xcframework")

        given(cacheStorage).fetch(
            .value(Set([CacheStorableItem(name: "C", hash: "C")])),
            cacheCategory: .value(.binaries)
        ).willReturn([.test(name: "C", hash: "C"): cXCFrameworkPath])
        given(cacheGraphMutator)
            .map(graph: .any, precompiledArtifacts: .any, sources: .any, keepSourceTargets: .any)
            .willReturn(graphs.output)

        // When
        _ = try await subject(
            exceptions: [.named("B")],
            precomputedTargetHashes: [
                TargetReference(projectPath: path, name: "B"): .test(hash: "B"),
                TargetReference(projectPath: path, name: "C"): .test(hash: "C"),
            ]
        ).map(graph: graphs.input, environment: MapperEnvironment())

        // Then
        verify(cacheGraphMutator)
            .map(
                graph: .any,
                precompiledArtifacts: .value([graphs.c: cXCFrameworkPath]),
                sources: .value([TargetQuery(stringLiteral: "B")]),
                keepSourceTargets: .any
            )
            .called(1)
    }
}

/// #15876: a resource bundle that builds for iOS and tvOS is cached once per platform, and each dependent embeds the
/// build for its own platform. An artifact stored under the target hash alone, as warms did before, is not read.
@Suite(.coverageAttribution)
struct TargetsToCacheBinariesMultiPlatformBundleTests {
    private let cacheStorage = MockCacheStoring()
    private let cacheGraphContentHasher = MockCacheGraphContentHashing()
    private let cacheGraphMutator = MockCacheGraphMutating()

    @Test(.inTemporaryDirectory) func map_replacesAMultiPlatformBundle_withOneCachedBundlePerPlatform() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let resources = Target.test(name: "Resources", destinations: [.iPhone, .appleTv], product: .bundle)
        let framework = Target.test(name: "Framework", destinations: [.iPhone, .appleTv], product: .staticFramework)
        let project = Project.test(path: path, targets: [framework, resources])
        let resourcesNode = GraphDependency.target(name: "Resources", path: path)
        let frameworkNode = GraphDependency.target(name: "Framework", path: path)
        let input = Graph.test(projects: [path: project], dependencies: [frameworkNode: [resourcesNode], resourcesNode: []])
        let resourcesGraphTarget = GraphTarget(path: path, target: resources, project: project)
        let iOSBundle = path.appending(components: "ios", "Resources.bundle")
        let tvOSBundle = path.appending(components: "tvos", "Resources.bundle")
        let platformHashes = try #require(resources.cachedBundlePlatformHashes(targetHash: "R"))
        let iOSHash = try #require(platformHashes[.iOS])
        let tvOSHash = try #require(platformHashes[.tvOS])

        let fetchedHashes = Captured<Set<String>>([])
        given(cacheStorage).fetch(.any, cacheCategory: .value(.binaries)).willProduce { items, _ in
            fetchedHashes.update { $0 = Set(items.map(\.hash)) }
            return [
                .test(name: "Resources", hash: "R"): path.appending(components: "stale", "Resources.bundle"),
                .test(name: "Resources", hash: iOSHash): iOSBundle,
                .test(name: "Resources", hash: tvOSHash): tvOSBundle,
            ]
        }
        given(cacheGraphMutator)
            .map(graph: .any, precompiledArtifacts: .any, sources: .any, keepSourceTargets: .any)
            .willProduce { graph, precompiledArtifacts, _, _ in
                var graph = graph
                guard let bundle = precompiledArtifacts[resourcesGraphTarget] else { return graph }
                graph.dependencies = [frameworkNode: [.bundle(path: bundle)], .bundle(path: bundle): []]
                return graph
            }

        let (got, _, _) = try await subject(
            precomputedTargetHashes: [TargetReference(projectPath: path, name: "Resources"): .test(hash: "R")]
        ).map(graph: input, environment: MapperEnvironment())

        #expect(fetchedHashes.value == [iOSHash, tvOSHash])
        #expect(got.dependencies[frameworkNode] == [.bundle(path: iOSBundle), .bundle(path: tvOSBundle)])
        #expect(got.dependencyConditions[GraphEdge(from: frameworkNode, to: .bundle(path: iOSBundle))] == .when([
            .ios,
            .catalyst,
        ]))
        #expect(got.dependencyConditions[GraphEdge(from: frameworkNode, to: .bundle(path: tvOSBundle))] == .when([.tvos]))
    }

    @Test(.inTemporaryDirectory) func map_keepsAMultiPlatformBundleAsSource_whenAPlatformIsMissing() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let resources = Target.test(name: "Resources", destinations: [.iPhone, .appleTv], product: .bundle)
        let project = Project.test(path: path, targets: [resources])
        let input = Graph.test(projects: [path: project])
        let platformHashes = try #require(resources.cachedBundlePlatformHashes(targetHash: "R"))
        let iOSHash = try #require(platformHashes[.iOS])

        given(cacheStorage).fetch(.any, cacheCategory: .value(.binaries)).willReturn([
            .test(name: "Resources", hash: "R"): path.appending(components: "stale", "Resources.bundle"),
            .test(name: "Resources", hash: iOSHash): path.appending(components: "ios", "Resources.bundle"),
        ])
        let replaced = Captured<[GraphTarget: AbsolutePath]?>(nil)
        given(cacheGraphMutator)
            .map(graph: .any, precompiledArtifacts: .any, sources: .any, keepSourceTargets: .any)
            .willProduce { graph, precompiledArtifacts, _, _ in
                replaced.update { $0 = precompiledArtifacts }
                return graph
            }

        _ = try await subject(
            precomputedTargetHashes: [TargetReference(projectPath: path, name: "Resources"): .test(hash: "R")]
        ).map(graph: input, environment: MapperEnvironment())

        #expect(replaced.value == [:])
    }

    private func subject(precomputedTargetHashes: [TargetReference: TargetContentHash]) -> TargetsToCacheBinariesGraphMapper {
        let debuggingMetadataReader = MockCachedModuleDebuggingMetadataReading()
        given(debuggingMetadataReader).sourceMappings(artifact: .any, target: .any).willReturn([])
        return TargetsToCacheBinariesGraphMapper(
            config: .test(),
            cacheGraphContentHasher: cacheGraphContentHasher,
            decider: CacheProfileTargetReplacementDecider(profile: .allPossible, exceptions: []),
            configuration: "Debug",
            cacheGraphMutator: cacheGraphMutator,
            cacheStorage: cacheStorage,
            precomputedTargetHashes: precomputedTargetHashes,
            debuggingMetadataReader: debuggingMetadataReader
        )
    }
}

private final class Captured<Value: Sendable>: Sendable {
    private let state: Mutex<Value>
    init(_ value: Value) { state = Mutex(value) }
    var value: Value { state.withLock { $0 } }
    func update(_ body: (inout Value) -> Void) { state.withLock { body(&$0) } }
}
