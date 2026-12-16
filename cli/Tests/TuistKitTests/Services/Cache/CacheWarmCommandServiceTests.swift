#if canImport(TuistCacheEE)
    import FileSystem
    import FileSystemTesting
    import Foundation
    import Mockable
    import Path
    import Synchronization
    import Testing
    import TuistAlert
    import TuistAutomation
    import TuistCache
    import TuistConfig
    import TuistConfigLoader
    import TuistCore
    import TuistEnvironment
    import TuistGit
    import TuistHasher
    import TuistProcess
    import TuistRootDirectoryLocator
    import TuistServer
    import TuistSupport
    import TuistXcodeBuildProducts
    import XcodeGraph

    import TestCoverageAttribution
    @testable import TuistCacheEE
    @testable import TuistKit
    @testable import TuistTesting

    @Suite(.coverageAttribution)
    struct CacheWarmCommandServiceTests {
        private let config = Tuist.test()
        private let cacheStorage = MockCacheStoring()
        private let localCacheStorage = MockCacheStoring()
        private let cacheStorageFactory = MockCacheStorageFactorying()
        private let generatorFactory = MockCacheGeneratorFactorying()
        private let preloadGenerator = MockGenerating()
        private let generator = MockGenerating()
        private let defaultConfigurationFetcher = MockDefaultConfigurationFetching()
        private let xcodeBuildController = MockXcodeBuildControlling()
        private let simulatorController = MockSimulatorControlling()
        private let xcodeProjectBuildDirectoryLocator = MockXcodeProjectBuildDirectoryLocating()
        private let contentHasher = MockContentHashing()
        private let cacheGraphContentHasher = MockCacheGraphContentHashing()
        private let configLoader = MockConfigLoading()
        private let gitController = MockGitControlling()
        private let rootDirectoryLocator = MockRootDirectoryLocating()
        private let fileSystem = FileSystem()
        private let commandRunner = MockCommandRunning()

        @Test(.inTemporaryDirectory) func run_usesLocalCacheStorage_whenNoUpload() async throws {
            try await run(noUpload: true)

            verify(localCacheStorage)
                .store(.any, cacheCategory: .value(.binaries))
                .called(1)
            verify(cacheStorage)
                .store(.any, cacheCategory: .any)
                .called(0)
            verify(cacheStorageFactory)
                .cacheLocalStorage()
                .called(1)
        }

        @Test(.inTemporaryDirectory) func run_handsTheHashesItComputedToTheWarmProjectGenerator() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let fingerprints = ["ios-device": "device-hash", "ios-simulator": "simulator-hash"]
            var targetHash = TargetContentHash.test(hash: "fixtures-hash")
            targetHash.binaryCacheFingerprints = fingerprints

            try await run(noUpload: false, fingerprints: fingerprints)

            verify(generatorFactory)
                .binaryCacheWarming(
                    config: .any,
                    targetsToBinaryCache: .any,
                    configuration: .any,
                    cacheStorage: .any,
                    targetHashes: .value([
                        TargetReference(projectPath: temporaryDirectory, name: "Fixtures"): targetHash,
                    ]),
                    coverage: .any,
                    sdkSelection: .value(.all)
                )
                .called(1)
            verify(cacheStorage)
                .lookup(
                    .matching { items in
                        items.count == 1 && items.first?.metadata.binaryCacheFingerprints == fingerprints
                    },
                    cacheCategory: .value(.binaries),
                    preserving: .value([])
                )
                .called(1)
            verify(cacheStorage)
                .fetch(.any, cacheCategory: .any)
                .called(0)
        }

        /// Hashing a target runs its `additionalHashingInputs` scripts, and excluding one also makes its
        /// dependents unhashable, which is what stops a warm from storing artifacts the same profile could
        /// never read back. So a narrowing profile keeps its exclusions on the hashing call, and the
        /// resulting map is too narrow to hand to binary replacement, which runs under `.allPossible`.
        @Test(.inTemporaryDirectory) func run_keepsProfileExclusions_andHandsOverNoHashes() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let externalProjectPath = temporaryDirectory.appending(component: "external")
            let localTarget = Target.test(name: "Local", product: .framework)
            let externalTarget = Target.test(name: "External", product: .framework)
            let localProject = Project.test(path: temporaryDirectory, targets: [localTarget])
            let externalProject = Project.test(
                path: externalProjectPath,
                targets: [externalTarget],
                type: .external(hash: nil)
            )
            let externalGraphTarget = GraphTarget(
                path: externalProjectPath,
                target: externalTarget,
                project: externalProject
            )
            let graph = Graph.test(
                path: temporaryDirectory,
                workspace: .test(path: temporaryDirectory),
                projects: [temporaryDirectory: localProject, externalProjectPath: externalProject]
            )

            given(configLoader).loadConfig(path: .value(temporaryDirectory)).willReturn(config)
            given(cacheStorageFactory).cacheStorage(config: .value(config)).willReturn(cacheStorage)
            given(cacheStorageFactory).cacheLocalStorage().willReturn(localCacheStorage)
            given(generatorFactory)
                .binaryCacheWarmingPreload(config: .value(config), targetsToBinaryCache: .value([]), coverage: .any)
                .willReturn(preloadGenerator)
            given(preloadGenerator)
                .load(path: .value(temporaryDirectory), options: .value(config.project.generatedProject?.generationOptions))
                .willReturn(graph)
            given(defaultConfigurationFetcher)
                .fetch(configuration: .any, defaultConfiguration: .any, graph: .value(graph))
                .willReturn("Debug")
            given(cacheGraphContentHasher)
                .contentHashes(
                    for: .value(graph),
                    configuration: .any,
                    defaultConfiguration: .any,
                    excludedTargets: .value(["Local"]),
                    destination: .value(nil),
                    coverage: .value(.off)
                )
                .willReturn([externalGraphTarget: .test(hash: "external-hash")])
            given(cacheStorage).lookup(.any, cacheCategory: .value(.binaries), preserving: .any).willReturn([:])
            given(cacheStorage).republishIfNeeded(.any, cacheCategory: .value(.binaries)).willReturn()
            given(generatorFactory)
                .binaryCacheWarming(
                    config: .any,
                    targetsToBinaryCache: .any,
                    configuration: .any,
                    cacheStorage: .any,
                    targetHashes: .any,
                    coverage: .any,
                    sdkSelection: .any
                )
                .willReturn(generator)
            given(generator)
                .generateWithGraph(path: .value(temporaryDirectory), options: .any)
                .willReturn((temporaryDirectory, graph, MapperEnvironment()))
            given(cacheStorage).store(.any, cacheCategory: .value(.binaries)).willReturn([])

            try await subject.run(
                path: temporaryDirectory.pathString,
                configuration: nil,
                targetsToBinaryCache: [],
                externalOnly: true,
                generateOnly: true,
                noUpload: false,
                cacheProfile: nil,
                scratchDirectory: nil
            )

            verify(generatorFactory)
                .binaryCacheWarming(
                    config: .any,
                    targetsToBinaryCache: .matching { targets in
                        Set(targets.values.flatMap { $0 }) == [TargetQuery(stringLiteral: "External")]
                    },
                    configuration: .any,
                    cacheStorage: .any,
                    targetHashes: .value([:]),
                    coverage: .any,
                    sdkSelection: .value(.all)
                )
                .called(1)
        }

        @Test(.inTemporaryDirectory) func run_usesConfiguredCacheStorage_whenUploading() async throws {
            try await run(noUpload: false)

            verify(cacheStorage)
                .store(.any, cacheCategory: .value(.binaries))
                .called(1)
            verify(localCacheStorage)
                .store(.any, cacheCategory: .any)
                .called(0)
            verify(cacheStorageFactory)
                .cacheLocalStorage()
                .called(0)
        }

        @Test(.inTemporaryDirectory) func run_republishesLocalHits_whenUploading() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let path = temporaryDirectory.appending(components: "Binaries", "Fixtures.bundle")
            let fingerprints = ["ios-simulator": "simulator-hash"]

            try await run(
                noUpload: false,
                fingerprints: fingerprints,
                fetched: [CacheItem(name: "Fixtures", hash: "fixtures-hash", source: .local, cacheCategory: .binaries): path]
            )

            verify(cacheStorage)
                .republishIfNeeded(
                    .matching { items in
                        items.count == 1 && items.first?.key.hash == "fixtures-hash"
                            && items.first?.key.metadata.binaryCacheFingerprints == fingerprints && items.first?.value == path
                    },
                    cacheCategory: .value(.binaries)
                )
                .called(1)
        }

        @Test(.inTemporaryDirectory) func run_storesMissesBeforeRepublishingLocalHits() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let path = temporaryDirectory.appending(components: "Binaries", "Cached.bundle")
            let failure = CacheUploadFailure(
                item: CacheStorableItem(name: "Cached", hash: "cached-hash"),
                reason: "request timed out"
            )

            let error = await #expect(throws: CacheWarmCommandServiceError.self) {
                try await run(
                    noUpload: false,
                    fetched: [CacheItem(name: "Cached", hash: "cached-hash", source: .local, cacheCategory: .binaries): path],
                    cachedTarget: true,
                    republishError: CacheUploadError(failures: [failure])
                )
            }

            #expect(error?.errorDescription?.contains("  - Cached (cached-hash): request timed out") == true)
            verify(cacheStorage)
                .store(.any, cacheCategory: .value(.binaries))
                .called(1)
            verify(cacheStorage)
                .republishIfNeeded(
                    .matching { $0.keys.map(\.name) == ["Cached"] },
                    cacheCategory: .value(.binaries)
                )
                .called(1)
        }

        @Test(.inTemporaryDirectory) func run_doesNotRepublishLocalHits_whenNoUpload() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let path = temporaryDirectory.appending(components: "Binaries", "Fixtures.bundle")

            try await run(
                noUpload: true,
                fetched: [CacheItem(name: "Fixtures", hash: "fixtures-hash", source: .local, cacheCategory: .binaries): path]
            )

            verify(cacheStorage)
                .republishIfNeeded(.any, cacheCategory: .any)
                .called(0)
        }

        @Test(.inTemporaryDirectory) func run_doesNotRepublishLocalHits_whenGenerateOnly() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let path = temporaryDirectory.appending(components: "Binaries", "Fixtures.bundle")

            try await run(
                noUpload: false,
                fetched: [CacheItem(name: "Fixtures", hash: "fixtures-hash", source: .local, cacheCategory: .binaries): path],
                generateOnly: true
            )

            verify(cacheStorage)
                .republishIfNeeded(.any, cacheCategory: .any)
                .called(0)
        }

        @Test(.inTemporaryDirectory) func run_fails_listing_the_targets_that_failed_to_upload() async throws {
            let failure = CacheUploadFailure(
                item: CacheStorableItem(name: "Fixtures", hash: "fixtures-hash"),
                reason: "request timed out"
            )

            let error = await #expect(throws: CacheWarmCommandServiceError.self) {
                try await run(noUpload: false, storeError: CacheUploadError(failures: [failure]))
            }

            #expect(error?.errorDescription?.contains("  - Fixtures (fixtures-hash): request timed out") == true)
        }

        @Test(.inTemporaryDirectory) func run_passesRequestedConfigurationToContentHasher() async throws {
            try await run(noUpload: false, configuration: "Release")
        }

        @Test(.inTemporaryDirectory) func run_usesAndPreservesCallerOwnedScratchDirectory() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let scratchDirectory = temporaryDirectory.appending(component: "cache-warm")

            try await run(noUpload: false, scratchDirectory: scratchDirectory)

            #expect(try await fileSystem.exists(scratchDirectory, isDirectory: true))
            #expect(try await fileSystem.exists(scratchDirectory.appending(component: "derived-data"), isDirectory: true))
            #expect(try await fileSystem.exists(scratchDirectory.appending(component: "Metadatas"), isDirectory: true))
        }

        @Test(.inTemporaryDirectory) func run_rejectsNonEmptyCallerOwnedScratchDirectoryBeforeLoadingConfig() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let scratchDirectory = temporaryDirectory.appending(component: "cache-warm")
            let existingFile = scratchDirectory.appending(component: "existing")
            try await fileSystem.makeDirectory(at: scratchDirectory)
            try await fileSystem.touch(existingFile)

            await #expect(throws: CacheWarmScratchDirectoryError.notEmpty(scratchDirectory)) {
                try await run(noUpload: false, scratchDirectory: scratchDirectory)
            }
            #expect(try await fileSystem.exists(existingFile))
            verify(configLoader)
                .loadConfig(path: .any)
                .called(0)
        }

        @Test(.inTemporaryDirectory) func run_rejectsCallerOwnedScratchDirectoryForForeignBuildTargets() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let scratchDirectory = temporaryDirectory.appending(component: "cache-warm")
            let foreignBuild = ForeignBuild(
                script: "build",
                inputs: [],
                output: .xcframework(
                    path: temporaryDirectory.appending(component: "Fixtures.xcframework"),
                    linking: .dynamic
                )
            )

            await #expect(throws: CacheWarmForeignBuildOutputValidatorError.unsupported(
                scratchDirectory: scratchDirectory,
                targetNames: ["Fixtures"]
            )) {
                try await run(
                    noUpload: false,
                    scratchDirectory: scratchDirectory,
                    foreignBuild: foreignBuild
                )
            }
            verify(generatorFactory)
                .binaryCacheWarming(
                    config: .any,
                    targetsToBinaryCache: .any,
                    configuration: .any,
                    cacheStorage: .any,
                    targetHashes: .any,
                    coverage: .any,
                    sdkSelection: .any
                )
                .called(0)
        }

        @Test(.inTemporaryDirectory) func run_placesCompilationCacheInCallerOwnedScratchDirectory() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let scratchDirectory = temporaryDirectory.appending(component: "cache-warm")
            let compilationCachePath = scratchDirectory.appending(component: "CompilationCache.noindex")

            given(xcodeBuildController)
                .build(
                    .any,
                    scheme: .any,
                    destination: .any,
                    rosetta: .any,
                    derivedDataPath: .any,
                    clean: .any,
                    arguments: .any,
                    passthroughXcodeBuildArguments: .any
                )
                .willReturn()

            try await run(
                noUpload: false,
                scratchDirectory: scratchDirectory,
                schemes: [.test(name: "Bundles-Cache-iOS")]
            )

            verify(xcodeBuildController)
                .build(
                    .any,
                    scheme: .value("Bundles-Cache-iOS"),
                    destination: .any,
                    rosetta: .any,
                    derivedDataPath: .any,
                    clean: .any,
                    arguments: .matching {
                        $0.contains(.xcarg("COMPILATION_CACHE_CAS_PATH", compilationCachePath.pathString))
                    },
                    passthroughXcodeBuildArguments: .any
                )
                .called(1)
        }

        /// A resource bundle's compiled assets only work on the platform they were built for, so a bundle that builds for
        /// iOS and tvOS has to be stored once per platform. Storing both builds under the target's hash let the last
        /// platform built overwrite the other one (#15876), and since a warm never replaces a stored hash, a cache that
        /// already holds such an artifact must not count as warm.
        @Test(.inTemporaryDirectory) func run_storesAMultiPlatformBundleOncePerPlatform() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let scratchDirectory = temporaryDirectory.appending(component: "cache-warm")
            given(xcodeBuildController)
                .build(
                    .any, scheme: .any, destination: .any, rosetta: .any, derivedDataPath: .any, clean: .any,
                    arguments: .any, passthroughXcodeBuildArguments: .any
                )
                .willProduce { _, _, _, _, derivedDataPath, _, arguments, _ in
                    let derivedDataPath = try #require(derivedDataPath)
                    let (platform, productsDirectoryName) = if arguments
                        .contains(.destination("generic/platform=tvOS Simulator"))
                    {
                        ("tvOS", "Debug-appletvsimulator")
                    } else {
                        ("iOS", "Debug-iphonesimulator")
                    }
                    let bundle = derivedDataPath.appending(components: [
                        "Build",
                        "Products",
                        productsDirectoryName,
                        "Fixtures.bundle",
                    ])
                    try FileManager.default.createDirectory(atPath: bundle.pathString, withIntermediateDirectories: true)
                    #expect(FileManager.default.createFile(
                        atPath: bundle.appending(component: "Platform").pathString,
                        contents: Data(platform.utf8)
                    ))
                }

            try await run(
                noUpload: false,
                scratchDirectory: scratchDirectory,
                schemes: [.test(name: "Bundles-Cache-iOS"), .test(name: "Bundles-Cache-tvOS")],
                targetDestinations: [.iPhone, .appleTv],
                fetched: [
                    CacheItem(name: "Fixtures", hash: "fixtures-hash", source: .local, cacheCategory: .binaries):
                        temporaryDirectory.appending(components: "Binaries", "Fixtures.bundle"),
                ]
            )

            // Mockable reports a failed `verify` through XCTFail, which Swift Testing only records as a warning, so the
            // matchers capture what the warm looked up and stored and `#expect` checks it.
            let lookedUpHashes = Captured<[String]>([])
            verify(cacheStorage)
                .lookup(
                    .matching { items in lookedUpHashes.update { $0 = items.map(\.hash).sorted() }; return true },
                    cacheCategory: .any,
                    preserving: .any
                )
                .called(1)
            let storedPlatformsByHash = Captured<[String: String]>([:])
            verify(cacheStorage)
                .store(
                    .matching { stored in
                        storedPlatformsByHash.update { result in
                            for (item, paths) in stored where item.name == "Fixtures" {
                                let platform = paths.first(where: { $0.extension == "bundle" }).flatMap {
                                    FileManager.default.contents(atPath: $0.appending(component: "Platform").pathString)
                                }
                                result[item.hash] = platform.map { String(decoding: $0, as: UTF8.self) } ?? "none"
                            }
                        }
                        return true
                    },
                    cacheCategory: .any
                )
                .called(1)

            let lookedUp = lookedUpHashes.value
            let storedPlatforms = storedPlatformsByHash.value
            #expect(lookedUp.count == 2)
            #expect(!lookedUp.contains("fixtures-hash"))
            #expect(storedPlatforms.count == 2)
            #expect(Set(storedPlatforms.values) == ["iOS", "tvOS"])
            #expect(Set(storedPlatforms.keys) == Set(lookedUp))
        }

        @Test(.inTemporaryDirectory) func run_reclaimsADestinationsBuildOutputBeforeBuildingTheNextOne() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let scratchDirectory = temporaryDirectory.appending(component: "cache-warm")
            let recorder = BuildRecorder()

            given(xcodeBuildController)
                .build(
                    .any,
                    scheme: .any,
                    destination: .any,
                    rosetta: .any,
                    derivedDataPath: .any,
                    clean: .any,
                    arguments: .any,
                    passthroughXcodeBuildArguments: .any
                )
                // Mockable hands this a synchronous closure even for an async requirement, so the seeding
                // and the observation both go through FileManager rather than FileSystem.
                .willProduce { _, _, _, _, derivedDataPath, _, arguments, passthroughXcodeBuildArguments in
                    let fileManager = FileManager.default
                    let derivedDataPath = try #require(derivedDataPath)
                    let productsDirectoryName = if arguments.contains(.destination("generic/platform=iOS Simulator")) {
                        "Debug-iphonesimulator"
                    } else if arguments.contains(.destination("generic/platform=iOS")) {
                        "Debug-iphoneos"
                    } else {
                        "Debug"
                    }

                    // macOS is built last, so what it sees is the peak the whole command has to fit on disk.
                    if productsDirectoryName == "Debug" {
                        recorder.recordIOSOutputAtLastBuild([
                            derivedDataPath.appending(components: ["Build", "Products", "Debug-iphonesimulator"]),
                            derivedDataPath.appending(components: ["Build", "Products", "Debug-iphoneos"]),
                            derivedDataPath.appending(components: [
                                "Build",
                                "Intermediates.noindex",
                                "Fixtures.build",
                                "Debug-iphonesimulator",
                            ]),
                        ].filter { fileManager.fileExists(atPath: $0.pathString) })
                    }

                    let index = try #require(passthroughXcodeBuildArguments.firstIndex(of: "-resultBundlePath"))
                    let resultBundlePath = try AbsolutePath(validating: passthroughXcodeBuildArguments[index + 1])
                    recorder.recordResultBundle(resultBundlePath)

                    for directory in [
                        resultBundlePath,
                        derivedDataPath.appending(components: ["Build", "Products", productsDirectoryName]),
                        derivedDataPath.appending(components: [
                            "Build",
                            "Intermediates.noindex",
                            "Fixtures.build",
                            productsDirectoryName,
                        ]),
                    ] {
                        try fileManager.createDirectory(atPath: directory.pathString, withIntermediateDirectories: true)
                        #expect(fileManager.createFile(
                            atPath: directory.appending(component: "Output").pathString,
                            contents: Data("output".utf8)
                        ))
                    }
                }

            try await run(
                noUpload: false,
                scratchDirectory: scratchDirectory,
                schemes: [.test(name: "Binaries-Cache-iOS"), .test(name: "Binaries-Cache-macOS")]
            )

            #expect(recorder.iOSOutputAtLastBuild == [])
            // The configuration's own directory holds host products every destination links against, so it is
            // the one the warm keeps.
            #expect(try await fileSystem.exists(
                scratchDirectory.appending(components: ["derived-data", "Build", "Products", "Debug"])
            ))
            #expect(recorder.resultBundlePaths.count == 3)
            for resultBundlePath in recorder.resultBundlePaths {
                #expect(try await fileSystem.exists(resultBundlePath) == false)
            }
        }

        @Test(
            .inTemporaryDirectory,
            .withMockedEnvironment()
        ) func run_buildsRepositoryTargetsWithCoverage_whenTheEnvironmentTurnsCoverageOn() async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            stubFrameworkBuilds()
            stubXCFrameworkCreation()

            try await run(
                noUpload: true,
                schemes: [.test(name: "Binaries-Cache-iOS")],
                targetProduct: .framework,
                projectSettings: .test(defaultSettings: .recommended),
                coverageVariable: "1"
            )

            verify(cacheGraphContentHasher)
                .contentHashes(
                    for: .any, configuration: .any, defaultConfiguration: .any, excludedTargets: .any, destination: .any,
                    coverage: .value(.on)
                )
                .called(1)
            verify(generatorFactory)
                .binaryCacheWarming(
                    config: .any, targetsToBinaryCache: .any, configuration: .any, cacheStorage: .any, targetHashes: .any,
                    coverage: .value(.on), sdkSelection: .value(.all)
                )
                .called(1)
            verify(xcodeBuildController)
                .build(
                    .any,
                    scheme: .any,
                    destination: .any,
                    rosetta: .any,
                    derivedDataPath: .any,
                    clean: .any,
                    arguments: .any,
                    passthroughXcodeBuildArguments: .matching { arguments in
                        arguments
                            .contains(
                                "CLANG_COVERAGE_MAPPING=$(TUIST_BINARY_CACHE_COVERAGE_MAPPING_$(TUIST_BINARY_CACHE_COVERAGE))"
                            )
                            && arguments.contains { $0.hasPrefix("TUIST_BINARY_CACHE_COVERAGE_SWIFT_FLAGS_YES=")
                                && $0.contains("-coverage-prefix-map \"\(temporaryDirectory.pathString)=/TUIST_SOURCE_ROOT\"")
                            }
                    }
                )
                .called(2)
        }

        @Test(.inTemporaryDirectory) func run_buildsPlainBinaries_whenWarmingWithoutCoverage() async throws {
            stubFrameworkBuilds()
            stubXCFrameworkCreation()

            try await run(
                noUpload: true,
                schemes: [.test(name: "Binaries-Cache-iOS")],
                targetProduct: .framework,
                projectSettings: .test(defaultSettings: .recommended)
            )

            verify(xcodeBuildController)
                .build(
                    .any,
                    scheme: .any,
                    destination: .any,
                    rosetta: .any,
                    derivedDataPath: .any,
                    clean: .any,
                    arguments: .any,
                    passthroughXcodeBuildArguments: .matching { arguments in
                        !arguments.contains { $0.hasPrefix("CLANG_COVERAGE_MAPPING=") }
                    }
                )
                .called(2)
        }

        @Test(.inTemporaryDirectory, .withMockedEnvironment(), arguments: [nil, "1"] as [String?])
        func run_recordsTheRootAsAnAliasInDebugInformation(coverageVariable: String?) async throws {
            let root = try #require(FileSystem.temporaryTestDirectory).pathString
            stubFrameworkBuilds()
            stubXCFrameworkCreation()

            try await run(
                noUpload: true,
                schemes: [.test(name: "Binaries-Cache-iOS")],
                targetProduct: .framework,
                projectSettings: .test(defaultSettings: .recommended),
                coverageVariable: coverageVariable
            )

            verify(xcodeBuildController)
                .build(
                    .any,
                    scheme: .any,
                    destination: .any,
                    rosetta: .any,
                    derivedDataPath: .any,
                    clean: .any,
                    arguments: .any,
                    passthroughXcodeBuildArguments: .matching { arguments in
                        // Command-line settings replace each other, so coverage and prefix-map flags share one value.
                        let swiftFlags = arguments.filter { $0.hasPrefix("OTHER_SWIFT_FLAGS=") }
                        return arguments.contains("CLANG_ENABLE_MODULE_DEBUGGING=NO")
                            && arguments.contains { $0.hasPrefix("TUIST_BINARY_CACHE_DEBUG_PREFIX_MAP_SWIFT_FLAGS=")
                                && $0.contains("-no-clang-module-breadcrumbs")
                                && $0.contains("-debug-prefix-map \"\(root)=/^root\"")
                            }
                            && arguments.contains { $0.hasPrefix("TUIST_BINARY_CACHE_DEBUG_PREFIX_MAP_CFLAGS=")
                                && $0.contains("\"-fdebug-prefix-map=\(root)=/^root\"")
                            }
                            && swiftFlags.count == 1
                            && swiftFlags[0].hasSuffix(" $(TUIST_BINARY_CACHE_DEBUG_PREFIX_MAP_SWIFT_FLAGS)")
                            && swiftFlags[0].contains("TUIST_BINARY_CACHE_COVERAGE_SWIFT_FLAGS") == (coverageVariable != nil)
                    }
                )
                .called(2)
        }

        @Test(.inTemporaryDirectory)
        func run_leavesDebugInformationToTheCompilationCachePrefixMapping() async throws {
            stubFrameworkBuilds()
            stubXCFrameworkCreation()

            try await run(
                noUpload: true,
                schemes: [.test(name: "Binaries-Cache-iOS")],
                targetProduct: .framework,
                projectSettings: Settings.test(defaultSettings: .recommended)
                    .with(base: ["TUIST_PREFIX_MAPPING_ROOT_DIR": .string("/checkout")])
            )

            verify(xcodeBuildController)
                .build(
                    .any,
                    scheme: .any,
                    destination: .any,
                    rosetta: .any,
                    derivedDataPath: .any,
                    clean: .any,
                    arguments: .any,
                    passthroughXcodeBuildArguments: .matching { arguments in
                        !arguments.contains { $0.contains("DEBUG_PREFIX_MAP") || $0.hasPrefix("CLANG_ENABLE_MODULE_DEBUGGING=") }
                    }
                )
                .called(2)
        }

        @Test(.inTemporaryDirectory, .withMockedEnvironment())
        func run_buildsRepositoryTargetsWithCoverage_whenTheConfigTurnsCoverageOn() async throws {
            stubFrameworkBuilds()
            stubXCFrameworkCreation()

            try await run(
                noUpload: true,
                schemes: [.test(name: "Binaries-Cache-iOS")],
                targetProduct: .framework,
                projectSettings: .test(defaultSettings: .recommended),
                coverageOption: true
            )

            verify(generatorFactory)
                .binaryCacheWarmingPreload(config: .any, targetsToBinaryCache: .any, coverage: .value(.on))
                .called(1)
            verify(cacheGraphContentHasher)
                .contentHashes(
                    for: .any, configuration: .any, defaultConfiguration: .any, excludedTargets: .any, destination: .any,
                    coverage: .value(.on)
                )
                .called(1)
            verify(generatorFactory)
                .binaryCacheWarming(
                    config: .any, targetsToBinaryCache: .any, configuration: .any, cacheStorage: .any, targetHashes: .any,
                    coverage: .value(.on), sdkSelection: .value(.all)
                )
                .called(1)
        }

        @Test(.inTemporaryDirectory, .withMockedEnvironment())
        func run_warmsPlainBinaries_whenTheConfigTurnsCoverageOnForAReleaseConfiguration() async throws {
            stubFrameworkBuilds()
            stubXCFrameworkCreation()

            try await run(
                noUpload: true,
                configuration: "Release",
                schemes: [.test(name: "Binaries-Cache-iOS")],
                targetProduct: .framework,
                projectSettings: .test(defaultSettings: .recommended),
                coverageOption: true
            )

            verify(cacheGraphContentHasher)
                .contentHashes(
                    for: .any, configuration: .any, defaultConfiguration: .any, excludedTargets: .any, destination: .any,
                    coverage: .value(.off)
                )
                .called(1)
            verify(generatorFactory)
                .binaryCacheWarming(
                    config: .any, targetsToBinaryCache: .any, configuration: .any, cacheStorage: .any, targetHashes: .any,
                    coverage: .value(.off), sdkSelection: .value(.all)
                )
                .called(1)
            verify(xcodeBuildController)
                .build(
                    .any, scheme: .any, destination: .any, rosetta: .any, derivedDataPath: .any, clean: .any,
                    arguments: .any,
                    passthroughXcodeBuildArguments: .matching { arguments in
                        !arguments.contains { $0.hasPrefix("CLANG_COVERAGE_MAPPING=") }
                    }
                )
                .called(2)
        }

        @Test(.inTemporaryDirectory, arguments: ["Debug", "Release"])
        func run_omitsToolchainRunpathsFromDeviceSlicesAndReleaseMacSlices(configuration: String) async throws {
            stubFrameworkBuilds()
            stubXCFrameworkCreation()

            try await run(
                noUpload: true,
                configuration: configuration,
                schemes: [.test(name: "Binaries-Cache-iOS"), .test(name: "Binaries-Cache-macOS")],
                targetProduct: .framework,
                projectSettings: .test(defaultSettings: .recommended)
            )

            verify(xcodeBuildController)
                .build(
                    .any, scheme: .any, destination: .any, rosetta: .any, derivedDataPath: .any, clean: .any,
                    arguments: .matching { arguments in
                        let isIOSDevice = arguments.contains(.destination("generic/platform=iOS"))
                        let isMac = !arguments.contains { if case .destination = $0 { true } else { false } }
                        let omitsRunpaths = arguments.contains(.xcarg("TUIST_SWIFT_BACK_DEPLOYMENT_RUNPATHS_build", ""))
                        return omitsRunpaths == (isIOSDevice || (isMac && configuration == "Release"))
                    },
                    passthroughXcodeBuildArguments: .any
                )
                .called(3)
        }

        @Test(.inTemporaryDirectory) func run_bundlesDSYMsIntoXCFrameworks_whenWarmingAReleaseConfiguration() async throws {
            stubFrameworkBuilds()
            stubXCFrameworkCreation()

            try await run(
                noUpload: true,
                configuration: "Release",
                schemes: [.test(name: "Binaries-Cache-iOS")],
                targetProduct: .framework,
                projectSettings: .test(defaultSettings: .recommended)
            )

            verify(xcodeBuildController)
                .build(
                    .any,
                    scheme: .any,
                    destination: .any,
                    rosetta: .any,
                    derivedDataPath: .any,
                    clean: .any,
                    arguments: .matching { $0.contains(.xcarg("DEBUG_INFORMATION_FORMAT", "dwarf-with-dsym")) },
                    passthroughXcodeBuildArguments: .any
                )
                .called(2)
            verify(xcodeBuildController)
                .createXCFramework(
                    arguments: .matching { arguments in
                        let slices = Self.xcframeworkSlices(arguments)
                        return slices.count == 2 && slices.allSatisfy { $0.debugSymbols == "\($0.framework).dSYM" }
                    },
                    output: .any
                )
                .called(1)
        }

        @Test(.inTemporaryDirectory) func run_bundlesDSYMsIntoXCFrameworks_whenWarmingADebugConfiguration() async throws {
            stubFrameworkBuilds()
            stubXCFrameworkCreation()

            try await run(
                noUpload: true,
                schemes: [.test(name: "Binaries-Cache-iOS")],
                targetProduct: .framework,
                projectSettings: .test(defaultSettings: .recommended)
            )

            // A configuration that turns debug symbols off leaves a static archive with nothing to record, and
            // admission then skips it, so the warm turns them back on for every slice.
            verify(xcodeBuildController)
                .build(
                    .any,
                    scheme: .any,
                    destination: .any,
                    rosetta: .any,
                    derivedDataPath: .any,
                    clean: .any,
                    arguments: .matching {
                        $0.contains(.xcarg("DEBUG_INFORMATION_FORMAT", "dwarf-with-dsym"))
                            && $0.contains(.xcarg("GCC_GENERATE_DEBUGGING_SYMBOLS", "YES"))
                    },
                    passthroughXcodeBuildArguments: .any
                )
                .called(2)
            verify(xcodeBuildController)
                .createXCFramework(
                    arguments: .matching { arguments in
                        let slices = Self.xcframeworkSlices(arguments)
                        return slices.count == 2 && slices.allSatisfy { $0.debugSymbols == "\($0.framework).dSYM" }
                    },
                    output: .any
                )
                .called(1)
        }

        @Test(.inTemporaryDirectory, .withScopedAlertController())
        func run_warnsOnceAboutBuiltTargetsItDidNotStore() async throws {
            stubFrameworkBuilds()
            stubXCFrameworkCreation()
            let source = try #require(FileSystem.temporaryTestDirectory).appending(components: "Sources", "Fixtures.swift")
            try await fileSystem.makeDirectory(at: source.parentDirectory)
            try await fileSystem.writeText("public let value = 42", at: source)
            given(commandRunner).run(arguments: .any, environment: .any, workingDirectory: .any).willProduce { _, _, _ in
                AsyncThrowingStream { $0.finish() }
            }

            try await run(
                noUpload: true,
                schemes: [.test(name: "Binaries-Cache-iOS")],
                targetProduct: .framework,
                projectSettings: .test(defaultSettings: .recommended),
                targetSources: [SourceFile(path: source)]
            )

            let warnings = AlertController.current.warnings().map(\.message).map { $0.plain() }
            #expect(warnings.contains("1 of 1 built targets were not stored and keep building from source: Fixtures"))
        }

        @Test(.inTemporaryDirectory)
        func metadataUsesTheCustomXcodeProjectNameAndIsolatesUnsupportedTargets() async throws {
            let root = try #require(FileSystem.temporaryTestDirectory)
            let unsupported = try await debuggingInput(at: root.appending(component: "Unsupported"))
            let healthy = try await debuggingInput(at: root.appending(component: "Healthy"))
            given(commandRunner).run(arguments: .any, environment: .any, workingDirectory: .any).willProduce { arguments, _, _ in
                AsyncThrowingStream { continuation in
                    if arguments.last?.contains("Healthy") == true {
                        continuation.yield(.standardOutput(Array("/^root/Sources/Feature.swift\n".utf8)))
                    }
                    continuation.finish()
                }
            }
            #expect(try await !subject.writeDebuggingMetadata(
                unsupported.metadata, target: unsupported.target, artifact: unsupported.artifact,
                productsDirectories: [unsupported.products]
            ))
            #expect(try await subject.writeDebuggingMetadata(
                healthy.metadata, target: healthy.target, artifact: healthy.artifact,
                productsDirectories: [healthy.products]
            ))
            let relative = "Sources/Feature.swift"
            let path = healthy.artifact.appending(components: "macos-arm64", CachedModuleDebuggingMetadata.fileName)
            let recorded = try JSONDecoder().decode(CachedModuleDebuggingMetadata.self, from: await fileSystem.readFile(at: path))
            #expect(recorded.debugPaths[relative] == ["/^root/Sources/Feature.swift"])
            #expect(try await !fileSystem.exists(unsupported.artifact.appending(
                components: "macos-arm64", CachedModuleDebuggingMetadata.fileName
            )))
        }

        @Test(.inTemporaryDirectory, arguments: [true, false])
        func metadataMatchesSourcesRecordedThroughTheDebugPrefixMap(passesTheAlias: Bool) async throws {
            let root = try #require(FileSystem.temporaryTestDirectory)
            let fixture = try await debuggingInput(at: root)
            // Without compilation-cache prefix mapping, Xcode stages no per-target map naming `/^root`.
            try await fileSystem.remove(fixture.products.appending(component: "tuist-prefix-maps"))
            given(commandRunner).run(arguments: .any, environment: .any, workingDirectory: .any).willProduce { _, _, _ in
                AsyncThrowingStream { continuation in
                    continuation.yield(.standardOutput(Array("/^root/Sources/Feature.swift\n".utf8)))
                    continuation.finish()
                }
            }
            #expect(try await subject.writeDebuggingMetadata(
                fixture.metadata, target: fixture.target, artifact: fixture.artifact, productsDirectories: [fixture.products],
                debugPrefixMappings: passesTheAlias ? [["/^root": root.pathString]] : []
            ) == passesTheAlias)
            if passesTheAlias {
                let path = fixture.artifact.appending(components: "macos-arm64", CachedModuleDebuggingMetadata.fileName)
                let recorded = try JSONDecoder().decode(
                    CachedModuleDebuggingMetadata.self, from: await fileSystem.readFile(at: path)
                )
                #expect(recorded.debugPaths["Sources/Feature.swift"] == ["/^root/Sources/Feature.swift"])
            }
        }

        @Test(.inTemporaryDirectory)
        func linkedSymbolsWithoutTheModulesCodePublishNothingToRelocate() async throws {
            let root = try #require(FileSystem.temporaryTestDirectory)
            let fixture = try await debuggingInput(at: root)
            let dwarf = fixture.artifact.appending(
                components: "macos-arm64", "dSYMs", "Feature.framework.dSYM", "Contents", "Resources", "DWARF", "Feature"
            )
            try await fileSystem.makeDirectory(at: dwarf.parentDirectory)
            try await fileSystem.touch(dwarf)
            given(commandRunner).run(arguments: .any, environment: .any, workingDirectory: .any).willProduce { _, _, _ in
                AsyncThrowingStream { $0.finish() }
            }
            #expect(try await subject.writeDebuggingMetadata(
                fixture.metadata, target: fixture.target, artifact: fixture.artifact, productsDirectories: [fixture.products]
            ))
            let path = fixture.artifact.appending(components: "macos-arm64", CachedModuleDebuggingMetadata.fileName)
            let recorded = try JSONDecoder().decode(CachedModuleDebuggingMetadata.self, from: await fileSystem.readFile(at: path))
            #expect(recorded.debugPaths.isEmpty)
            #expect(recorded.sources == fixture.metadata.sources)
        }

        @Test(.inTemporaryDirectory, arguments: ["prefix-mapped", "symlinked", "unrelated"])
        func staticArchivesWhoseSourcesHoldNoCodePublishNothingToRelocate(compileUnitSpelling: String) async throws {
            let root = try #require(FileSystem.temporaryTestDirectory)
            let fixture = try await debuggingInput(at: root)
            // SwiftPM checkouts are symlinks into a shared source cache, so the compiler may spell the path through them.
            let checkout = root.appending(component: "checkout")
            try FileManager.default.createSymbolicLink(atPath: checkout.pathString, withDestinationPath: root.pathString)
            let compileUnit = switch compileUnitSpelling {
            case "prefix-mapped": "/^root/Sources/Feature.swift"
            case "symlinked": checkout.appending(components: "Sources", "Feature.swift").pathString
            default: "/^root/Sources/Unrelated.swift"
            }
            let stored = compileUnitSpelling != "unrelated"
            let units = """
            Feature(Feature.o):\tfile format Mach-O arm64
            0x0000000b: DW_TAG_compile_unit
                          DW_AT_language\t(DW_LANG_Swift)
                          DW_AT_name\t("\(compileUnit)")
            0x00000087: DW_TAG_compile_unit
                          DW_AT_name\t("_SwiftConcurrencyShims")
            """
            given(commandRunner).run(arguments: .any, environment: .any, workingDirectory: .any).willProduce { arguments, _, _ in
                AsyncThrowingStream { continuation in
                    if arguments.contains("--debug-info") {
                        continuation.yield(.standardOutput(Array(units.utf8)))
                    }
                    continuation.finish()
                }
            }
            #expect(try await subject.writeDebuggingMetadata(
                fixture.metadata, target: fixture.target, artifact: fixture.artifact, productsDirectories: [fixture.products]
            ) == stored)
            let path = fixture.artifact.appending(components: "macos-arm64", CachedModuleDebuggingMetadata.fileName)
            if stored {
                let recorded = try JSONDecoder().decode(
                    CachedModuleDebuggingMetadata.self,
                    from: await fileSystem.readFile(at: path)
                )
                #expect(recorded.debugPaths.isEmpty)
                #expect(recorded.sources == fixture.metadata.sources)
            } else {
                #expect(try await !fileSystem.exists(path))
            }
        }

        @Test(.inTemporaryDirectory, arguments: [Product.staticFramework, .staticLibrary], ["C", "Objective-C", "Swift"])
        func codeLessStaticProductsPublishWithRealCompilerOutput(product: Product, language: String) async throws {
            let root = try #require(FileSystem.temporaryTestDirectory)
            let fixture = try await debuggingInput(at: root, product: product)
            let source = try #require(fixture.target.target.sources.first?.path)
            try await fileSystem.writeText("// intentionally empty", at: source)
            let metadata = try await CachedModuleDebuggingMetadata.capture(target: fixture.target)
            let object = root.appending(component: "Feature.o")
            let runner = CommandRunner()
            let compiler = switch language {
            case "C": ["clang", "-x", "c"]
            case "Objective-C": ["clang", "-x", "objective-c"]
            default: ["swiftc", "-parse-as-library"]
            }
            _ = try await runner.capture(arguments: ["/usr/bin/xcrun"] + compiler + [
                "-g", "-c", source.pathString, "-o", object.pathString,
            ])
            var objects = [object.pathString]
            if language == "Objective-C" {
                let version = root.appending(component: "Feature_vers.c")
                try await fileSystem.writeText("""
                const unsigned char FeatureVersionString[] __attribute__((used)) = "@(#)PROGRAM:Feature  PROJECT:Example-3.2\\n";
                const double FeatureVersionNumber __attribute__((used)) = 3.2;
                """, at: version)
                let versionObject = root.appending(component: "Feature_vers.o")
                _ = try await runner.capture(arguments: [
                    "/usr/bin/xcrun", "clang", "-g", "-c", version.pathString, "-o", versionObject.pathString,
                ])
                objects.append(versionObject.pathString)
            }
            let slice = fixture.artifact.appending(component: "macos-arm64")
            let binary = product == .staticLibrary ? slice.appending(component: "libFeature.a")
                : slice.appending(components: "Feature.framework", "Feature")
            try await fileSystem.makeDirectory(at: binary.parentDirectory)
            _ = try await runner.capture(arguments: [
                "/usr/bin/xcrun", "libtool", "-static", "-o", binary.pathString,
            ] + objects)
            given(commandRunner).run(arguments: .any, environment: .any, workingDirectory: .any).willProduce {
                arguments, environment, directory in
                // Some Swift toolchains keep a line table for code-less files. Suppress it here to exercise
                // the compile-unit retry with the real archive and real --debug-info output on every toolchain.
                if language == "Swift", arguments.contains("--show-sources") {
                    return AsyncThrowingStream { $0.finish() }
                }
                return runner.run(arguments: arguments, environment: environment, workingDirectory: directory)
            }
            #expect(try await subject.writeDebuggingMetadata(
                metadata, target: fixture.target, artifact: fixture.artifact, productsDirectories: [fixture.products]
            ))
            let path = fixture.artifact.appending(components: "macos-arm64", CachedModuleDebuggingMetadata.fileName)
            let recorded = try JSONDecoder().decode(CachedModuleDebuggingMetadata.self, from: await fileSystem.readFile(at: path))
            #expect(recorded.debugPaths.isEmpty)
            #expect(recorded.sources == metadata.sources)
            #expect(try await CachedModuleDebuggingMetadata.sourceMappings(at: fixture.artifact, for: fixture.target) == [])
        }

        @Test(.inTemporaryDirectory, arguments: ["prefix-map", "info-plist", "empty-slices"])
        func malformedDebuggingInputsSkipPublicationRatherThanAbortTheWarm(kind: String) async throws {
            let root = try #require(FileSystem.temporaryTestDirectory)
            let fixture = try await debuggingInput(at: root)
            if kind == "prefix-map" {
                let map = fixture.products.appending(
                    components: "tuist-prefix-maps", "CustomProject.build", "Feature.build.json"
                )
                try await fileSystem.writeText("[]", at: map)
            } else if kind == "info-plist" {
                try await fileSystem.writeText("invalid property list", at: fixture.artifact.appending(component: "Info.plist"))
            } else {
                let info: [String: Any] = [
                    "AvailableLibraries": [[String: String]](), "CFBundlePackageType": "XFWK", "XCFrameworkFormatVersion": "1.0",
                ]
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                    .write(to: fixture.artifact.appending(component: "Info.plist").url)
            }
            #expect(try await !subject.writeDebuggingMetadata(
                fixture.metadata, target: fixture.target, artifact: fixture.artifact, productsDirectories: [fixture.products]
            ))
        }

        @Test(.inTemporaryDirectory)
        func scriptGeneratedPlaceholdersSkipOnlyTheirTargetWithoutClaimingMutation() async throws {
            let root = try #require(FileSystem.temporaryTestDirectory)
            let fixture = try await debuggingInput(at: root)
            let output = root.appending(component: "Generated.swift")
            var source = SourceFile(path: output, contentHash: try ContentHasher().hash("generated-file-Generated.swift"))
            source.contentHashIsPlaceholder = true
            var target = fixture.target.target
            target.sources.append(source)
            let graphTarget = GraphTarget(path: root, target: target, project: fixture.target.project)
            let before = try await CachedModuleDebuggingMetadata.capture(target: graphTarget)
            try await fileSystem.writeText("arbitrary script output", at: output)
            #expect(try await !subject.writeDebuggingMetadata(
                before, target: graphTarget, artifact: fixture.artifact, productsDirectories: [fixture.products]
            ))
            given(commandRunner).run(arguments: .any, environment: .any, workingDirectory: .any).willProduce { _, _, _ in
                AsyncThrowingStream { continuation in
                    continuation.yield(.standardOutput(Array("/^root/Sources/Feature.swift\n".utf8)))
                    continuation.finish()
                }
            }
            #expect(try await subject.writeDebuggingMetadata(
                fixture.metadata, target: fixture.target, artifact: fixture.artifact, productsDirectories: [fixture.products]
            ))
            let declared = try #require(fixture.target.target.sources.first?.path)
            try await fileSystem.writeText("mutated declared source", at: declared)
            do {
                _ = try await subject.writeDebuggingMetadata(
                    before, target: graphTarget, artifact: fixture.artifact, productsDirectories: [fixture.products]
                )
                Issue.record("An unsupported generated output must not hide mutation of a declared source")
            } catch let CacheWarmCommandServiceError.sourcesChangedDuringBuild(target) {
                #expect(target == "Feature")
            }
        }

        @Test(.inTemporaryDirectory)
        func metadataPublicationPropagatesSourceMutationAndCancellation() async throws {
            let root = try #require(FileSystem.temporaryTestDirectory)
            let fixture = try await debuggingInput(at: root)
            given(commandRunner).run(arguments: .any, environment: .any, workingDirectory: .any).willProduce { _, _, _ in
                AsyncThrowingStream { $0.finish(throwing: CancellationError()) }
            }
            await #expect(throws: CancellationError.self) {
                try await subject.writeDebuggingMetadata(
                    fixture.metadata, target: fixture.target, artifact: fixture.artifact, productsDirectories: [fixture.products]
                )
            }
            try await fileSystem.writeText("mutated", at: #require(fixture.target.target.sources.first?.path))
            do {
                _ = try await subject.writeDebuggingMetadata(
                    fixture.metadata, target: fixture.target, artifact: fixture.artifact, productsDirectories: [fixture.products]
                )
                Issue.record("Source mutation must abort publication")
            } catch let CacheWarmCommandServiceError.sourcesChangedDuringBuild(target) {
                #expect(target == "Feature")
            }
        }

        private func debuggingInput(at root: AbsolutePath, product: Product = .framework) async throws -> (
            target: GraphTarget, metadata: CachedModuleDebuggingMetadata, artifact: AbsolutePath, products: AbsolutePath
        ) {
            let source = root.appending(components: "Sources", "Feature.swift")
            try await fileSystem.makeDirectory(at: source.parentDirectory)
            try await fileSystem.writeText("public let value = 42", at: source)
            let target = Target.test(name: "Feature", product: product, sources: [SourceFile(path: source)])
            let project = Project.test(
                path: root, sourceRootPath: root, xcodeProjPath: root.appending(component: "CustomProject.xcodeproj"),
                name: "DisplayName", targets: [target]
            )
            let graphTarget = GraphTarget(path: root, target: target, project: project)
            let artifact = root.appending(component: "Feature.xcframework")
            try await fileSystem.makeDirectory(at: artifact.appending(component: "macos-arm64"))
            let library: [String: Any] = [
                "LibraryIdentifier": "macos-arm64",
                "LibraryPath": product == .staticLibrary ? "libFeature.a" : "Feature.framework",
                "SupportedPlatform": "macos", "SupportedArchitectures": ["arm64"],
            ]
            let info: [String: Any] = [
                "AvailableLibraries": [library], "CFBundlePackageType": "XFWK", "XCFrameworkFormatVersion": "1.0",
            ]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: artifact.appending(component: "Info.plist").url)
            let products = root.appending(component: "products")
            let prefixMap = products.appending(components: "tuist-prefix-maps", "CustomProject.build", "Feature.build.json")
            try await fileSystem.makeDirectory(at: prefixMap.parentDirectory)
            try await fileSystem.writeAsJSON(["/^root": root.pathString], at: prefixMap)
            return (graphTarget, try await CachedModuleDebuggingMetadata.capture(target: graphTarget), artifact, products)
        }

        private func stubXCFrameworkCreation() {
            given(xcodeBuildController).createXCFramework(arguments: .any, output: .any).willProduce { arguments, output in
                let libraries: [[String: Any]] = try Self.xcframeworkSlices(arguments).map { slice in
                    let simulator = slice.framework.contains("iphonesimulator")
                    let identifier = simulator ? "ios-arm64-simulator" : "ios-arm64"
                    try FileManager.default.createDirectory(
                        at: output.appending(component: identifier).url,
                        withIntermediateDirectories: true
                    )
                    var library: [String: Any] = [
                        "LibraryIdentifier": identifier, "LibraryPath": "Fixtures.framework",
                        "SupportedPlatform": "ios", "SupportedArchitectures": ["arm64"],
                    ]
                    if simulator { library["SupportedPlatformVariant"] = "simulator" }
                    return library
                }
                let info: [String: Any] = [
                    "AvailableLibraries": libraries,
                    "CFBundlePackageType": "XFWK",
                    "XCFrameworkFormatVersion": "1.0",
                ]
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                    .write(to: output.appending(component: "Info.plist").url)
            }
        }

        /// Stubs builds to lay out a `Fixtures.framework` in the products directory, plus its dSYM when the build asks
        /// for one, as Xcode does.
        private func stubFrameworkBuilds() {
            given(xcodeBuildController)
                .build(
                    .any,
                    scheme: .any,
                    destination: .any,
                    rosetta: .any,
                    derivedDataPath: .any,
                    clean: .any,
                    arguments: .any,
                    passthroughXcodeBuildArguments: .any
                )
                .willProduce { _, _, _, _, derivedDataPath, _, arguments, _ in
                    let fileManager = FileManager.default
                    let derivedDataPath = try #require(derivedDataPath)
                    let configuration = try #require(arguments.lazy.compactMap { argument -> String? in
                        if case let .configuration(configuration) = argument { return configuration }
                        return nil
                    }.first)
                    let sdk = arguments.contains(.destination("generic/platform=iOS Simulator")) ? "iphonesimulator" : "iphoneos"
                    let productsDirectory = derivedDataPath.appending(components: [
                        "Build", "Products", "\(configuration)-\(sdk)",
                    ])
                    var products = ["Fixtures.framework"]
                    if arguments.contains(.xcarg("DEBUG_INFORMATION_FORMAT", "dwarf-with-dsym")) {
                        products.append("Fixtures.framework.dSYM")
                    }
                    for product in products {
                        try fileManager.createDirectory(
                            atPath: productsDirectory.appending(component: product).pathString,
                            withIntermediateDirectories: true
                        )
                    }
                }
        }

        private static func xcframeworkSlices(_ arguments: [String]) -> [(framework: String, debugSymbols: String?)] {
            var slices: [(framework: String, debugSymbols: String?)] = []
            var index = arguments.startIndex
            while index < arguments.endIndex - 1 {
                switch arguments[index] {
                case "-framework":
                    slices.append((framework: arguments[index + 1], debugSymbols: nil))
                case "-debug-symbols":
                    guard !slices.isEmpty else { return [] }
                    slices[slices.count - 1].debugSymbols = arguments[index + 1]
                default:
                    break
                }
                index += 2
            }
            return slices
        }

        private final class Captured<Value: Sendable>: Sendable {
            private let state: Mutex<Value>
            init(_ value: Value) { state = Mutex(value) }
            var value: Value { state.withLock { $0 } }
            func update(_ body: (inout Value) -> Void) { state.withLock { body(&$0) } }
        }

        private final class BuildRecorder: Sendable {
            private struct State {
                var iOSOutputAtLastBuild: [AbsolutePath]?
                var resultBundlePaths: [AbsolutePath] = []
            }

            private let state = Mutex(State())

            func recordIOSOutputAtLastBuild(_ paths: [AbsolutePath]) {
                state.withLock { $0.iOSOutputAtLastBuild = paths }
            }

            func recordResultBundle(_ path: AbsolutePath) {
                state.withLock { $0.resultBundlePaths.append(path) }
            }

            var iOSOutputAtLastBuild: [AbsolutePath]? { state.withLock { $0.iOSOutputAtLastBuild } }
            var resultBundlePaths: [AbsolutePath] { state.withLock { $0.resultBundlePaths } }
        }

        private func run(
            noUpload: Bool,
            configuration: String? = nil,
            scratchDirectory: AbsolutePath? = nil,
            schemes: [Scheme] = [],
            foreignBuild: ForeignBuild? = nil,
            storeError: Error? = nil,
            fingerprints: [String: String] = [:],
            targetProduct: Product = .bundle,
            targetDestinations: Destinations = [.iPhone, .iPad],
            projectSettings: Settings = .test(),
            fetched: [CacheItem: AbsolutePath] = [:],
            generateOnly: Bool = false,
            cachedTarget: Bool = false,
            republishError: Error? = nil,
            coverageVariable: String? = nil,
            coverageOption: Bool = false,
            targetSources: [SourceFile] = []
        ) async throws {
            let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
            let config = coverageOption
                ? Tuist.test(project: .generated(.test(generationOptions: .test(coverage: .init(enabled: true)))))
                : config
            if coverageVariable != nil || coverageOption {
                Environment.mocked?.variables["TUIST_COVERAGE_ENABLED"] = coverageVariable
                given(gitController).isInGitRepository(workingDirectory: .any).willReturn(false)
            }
            given(rootDirectoryLocator).locate(from: .any).willReturn(temporaryDirectory)
            let resolvedConfiguration = configuration ?? "Debug"
            let target = Target.test(
                name: "Fixtures",
                destinations: targetDestinations,
                product: targetProduct,
                sources: targetSources,
                foreignBuild: foreignBuild
            )
            let cached = Target.test(name: "Cached", product: .bundle)
            let project = Project.test(
                path: temporaryDirectory,
                settings: projectSettings,
                targets: cachedTarget ? [target, cached] : [target],
                schemes: []
            )
            let graphTarget = GraphTarget(path: temporaryDirectory, target: target, project: project)
            var hashes: [GraphTarget: TargetContentHash] = [:]
            if cachedTarget {
                hashes[GraphTarget(path: temporaryDirectory, target: cached, project: project)] = .test(hash: "cached-hash")
            }
            let graph = Graph.test(
                path: temporaryDirectory,
                workspace: .test(path: temporaryDirectory, schemes: schemes),
                projects: [temporaryDirectory: project]
            )

            given(configLoader)
                .loadConfig(path: .value(temporaryDirectory))
                .willReturn(config)
            given(cacheStorageFactory)
                .cacheStorage(config: .value(config))
                .willReturn(cacheStorage)
            given(cacheStorageFactory)
                .cacheLocalStorage()
                .willReturn(localCacheStorage)
            given(generatorFactory)
                .binaryCacheWarmingPreload(
                    config: .value(config),
                    targetsToBinaryCache: .value([]),
                    coverage: .any
                )
                .willReturn(preloadGenerator)
            given(preloadGenerator)
                .load(path: .value(temporaryDirectory), options: .value(config.project.generatedProject?.generationOptions))
                .willReturn(graph)
            given(defaultConfigurationFetcher)
                .fetch(
                    configuration: .value(configuration),
                    defaultConfiguration: .value(config.project.generatedProject?.generationOptions.defaultConfiguration),
                    graph: .value(graph)
                )
                .willReturn(resolvedConfiguration)
            var targetHash = TargetContentHash.test(hash: "fixtures-hash")
            targetHash.binaryCacheFingerprints = fingerprints
            hashes[graphTarget] = targetHash
            given(cacheGraphContentHasher)
                .contentHashes(
                    for: .value(graph),
                    configuration: .value(configuration),
                    defaultConfiguration: .value(config.project.generatedProject?.generationOptions.defaultConfiguration),
                    excludedTargets: .value([]),
                    destination: .value(nil),
                    coverage: .any
                )
                .willReturn(hashes)
            given(cacheStorage)
                .lookup(.any, cacheCategory: .value(.binaries), preserving: .any)
                .willReturn(fetched.mapValues { $0 })
            if let republishError {
                given(cacheStorage)
                    .republishIfNeeded(.any, cacheCategory: .value(.binaries))
                    .willThrow(republishError)
            } else {
                given(cacheStorage)
                    .republishIfNeeded(.any, cacheCategory: .value(.binaries))
                    .willReturn()
            }
            given(generatorFactory)
                .binaryCacheWarming(
                    config: .value(config),
                    targetsToBinaryCache: .any,
                    configuration: .value(resolvedConfiguration),
                    cacheStorage: .any,
                    targetHashes: .any,
                    coverage: .any,
                    sdkSelection: .any
                )
                .willReturn(generator)
            given(generator)
                .generateWithGraph(
                    path: .value(temporaryDirectory),
                    options: .value(config.project.generatedProject?.generationOptions)
                )
                .willReturn((temporaryDirectory, graph, MapperEnvironment()))
            if let storeError {
                given(cacheStorage)
                    .store(.any, cacheCategory: .value(.binaries))
                    .willThrow(storeError)
            } else {
                given(cacheStorage)
                    .store(.any, cacheCategory: .value(.binaries))
                    .willReturn([])
            }
            given(localCacheStorage)
                .store(.any, cacheCategory: .value(.binaries))
                .willReturn([])

            try await subject.run(
                path: temporaryDirectory.pathString,
                configuration: configuration,
                targetsToBinaryCache: [],
                externalOnly: false,
                generateOnly: generateOnly,
                noUpload: noUpload,
                cacheProfile: nil,
                scratchDirectory: scratchDirectory?.pathString
            )
        }

        private var subject: CacheWarmCommandService {
            CacheWarmCommandService(
                generatorFactory: generatorFactory,
                cacheWarmGraphLinter: CacheWarmGraphLinter(),
                defaultConfigurationFetcher: defaultConfigurationFetcher,
                xcodeBuildController: xcodeBuildController,
                simulatorController: simulatorController,
                xcodeProjectBuildDirectoryLocator: xcodeProjectBuildDirectoryLocator,
                fileSystem: fileSystem,
                contentHasher: contentHasher,
                cacheGraphContentHasher: cacheGraphContentHasher,
                cacheStorageFactory: cacheStorageFactory,
                configLoader: configLoader,
                commandRunner: commandRunner,
                coverageBuildSourcesService: CoverageBuildSourcesService(
                    gitController: gitController,
                    rootDirectoryLocator: rootDirectoryLocator
                ),
                rootDirectoryLocator: rootDirectoryLocator
            )
        }
    }
#endif
