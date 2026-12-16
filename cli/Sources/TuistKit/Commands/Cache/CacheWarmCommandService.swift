import FileSystem
import Foundation
import Logging
import Path
import TuistAlert
import TuistAutomation
import TuistCache
import TuistConfig
import TuistConfigLoader
import TuistCore
import TuistEnvironment
import TuistExtension
import TuistHasher
import TuistLoader
import TuistLogging
import TuistPlugin
import TuistProcess
import TuistRootDirectoryLocator
import TuistServer
import TuistSupport
import TuistXcodeBuildProducts
import XcodeGraph
#if canImport(TuistCacheEE)
    import TuistCacheEE
#endif

#if canImport(TuistCacheEE)

    enum CacheWarmCommandServiceError: LocalizedError {
        case diskExhausted(scratchDirectory: AbsolutePath, space: VolumeSpace, underlyingError: Error)
        case uploadsFailed(failures: [CacheUploadFailure], storedCount: Int)
        case sourcesChangedDuringBuild(target: String)
        case coverageWithoutProject(AbsolutePath)
        case restrictedDestinationRequiresModernCache

        var errorDescription: String? {
            switch self {
            case .restrictedDestinationRequiresModernCache:
                return "Restricted destinations require modern per-SDK caching. Disable TUIST_LEGACY_MODULE_CACHE or use --destination all."
            case let .sourcesChangedDuringBuild(target):
                return "Sources for \(target) changed while warming the cache. Run the warm again with stable inputs."
            case let .coverageWithoutProject(path):
                return """
                Warming with coverage needs the checkout the coverage's files are relative to, and \(path.pathString) is \
                neither in a Git repository nor under a directory with Tuist manifests.
                """
            case let .uploadsFailed(failures, storedCount):
                let failedTargets = failures
                    .sorted { $0.item.name < $1.item.name }
                    .map { "  - \($0.item.name) (\($0.item.hash)): \($0.reason)" }
                    .joined(separator: "\n")
                return """
                \(failures.count) of \(failures.count + storedCount) targets failed to upload to the remote cache:
                \(failedTargets)

                If the failures were temporary, warming again uploads them. If every warm fails the same way, \
                resolve the reported cause first.
                """
            case let .diskExhausted(scratchDirectory, space, underlyingError):
                return """
                Warming the cache ran out of disk space. The volume holding the build's scratch directory \
                (\(scratchDirectory.pathString)) has \(space.formattedFreeSpace).

                A warm builds every scheme and destination before it stores anything, so it needs room for all of \
                them at once, on top of whatever else shares that volume — the compilation cache store and the \
                local binary cache included.

                The build reported: \(underlyingError.localizedDescription)
                """
            }
        }
    }

    // swiftlint:disable:next type_body_length
    public struct CacheWarmCommandService: CacheServicing {
        enum Destination {
            case simulator
            case device
        }

        /// Upper bound on concurrent `xcodebuild -create-xcframework` invocations. Each one is an
        /// independent, mostly I/O-bound process; benchmarking the phase showed it keeps speeding up to
        /// roughly the core count and then plateaus, so we scale with the machine but cap it to avoid
        /// oversubscribing disk on very-high-core hosts.
        private static let maxConcurrentXCFrameworkCreations = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))

        /// Link debug information while the producer's objects and CAS are still available. XCFramework slices
        /// carry the resulting dSYMs alongside source identities used to relocate breakpoints in the consumer.
        private static let debugInformationFormat = XcodeBuildArgument.xcarg("DEBUG_INFORMATION_FORMAT", "dwarf-with-dsym")
        /// A configuration may turn debug symbols off, commonly for dependencies. A static archive has no dSYM, so it
        /// would carry nothing to record and admission would skip it; the cached product keeps them regardless.
        private static let debugSymbols = XcodeBuildArgument.xcarg("GCC_GENERATE_DEBUGGING_SYMBOLS", "YES")
        /// Device and Catalyst slices are built with ACTION=build but can be embedded in an archive without
        /// relinking. Clear only the toolchain runpaths added by PackageInfoMapper.
        private static let omitToolchainRunpaths = XcodeBuildArgument.xcarg(
            "\(SwiftBackDeploymentLibrariesProvider.runpathsSettingPrefix)_build",
            ""
        )

        private let configLoader: ConfigLoading
        private let manifestLoader: ManifestLoading
        private let pluginService: PluginServicing
        private let generatorFactory: CacheGeneratorFactorying
        private let cacheWarmGraphLinter: CacheWarmGraphLinting
        private let defaultConfigurationFetcher: DefaultConfigurationFetching
        private let simulatorController: SimulatorControlling
        private let xcodeBuildController: XcodeBuildControlling
        private let xcodeProjectBuildDirectoryLocator: XcodeProjectBuildDirectoryLocating
        private let fileSystem: FileSysteming
        private let contentHasher: ContentHashing
        private let cacheGraphContentHasher: CacheGraphContentHashing
        private let cacheStorageFactory: CacheStorageFactorying
        private let scratchDirectoryPreparer: CacheWarmScratchDirectoryPreparing
        private let foreignBuildOutputValidator: CacheWarmForeignBuildOutputValidating
        private let buildOutputReclaimer: CacheWarmBuildOutputReclaimer
        private let commandRunner: CommandRunning
        private let coverageBuildSourcesService: CoverageBuildSourcesService
        private let rootDirectoryLocator: RootDirectoryLocating

        public init() {
            let contentHasher = ContentHasher()
            self.init(
                generatorFactory: CacheGeneratorFactory(contentHasher: contentHasher),
                cacheWarmGraphLinter: CacheWarmGraphLinter(),
                defaultConfigurationFetcher: DefaultConfigurationFetcher(),
                xcodeBuildController: XcodeBuildController(),
                simulatorController: SimulatorController(),
                xcodeProjectBuildDirectoryLocator: XcodeProjectBuildDirectoryLocator(),
                fileSystem: FileSystem(),
                contentHasher: contentHasher,
                cacheGraphContentHasher: CacheGraphContentHasher(contentHasher: contentHasher),
                cacheStorageFactory: Extension.cacheStorageFactory,
                configLoader: ConfigLoader(),
                scratchDirectoryPreparer: CacheWarmScratchDirectoryPreparer(),
                foreignBuildOutputValidator: CacheWarmForeignBuildOutputValidator()
            )
        }

        init(
            generatorFactory: CacheGeneratorFactorying,
            cacheWarmGraphLinter: CacheWarmGraphLinting,
            defaultConfigurationFetcher: DefaultConfigurationFetching,
            xcodeBuildController: XcodeBuildControlling,
            simulatorController: SimulatorControlling,
            xcodeProjectBuildDirectoryLocator: XcodeProjectBuildDirectoryLocating,
            fileSystem: FileSysteming,
            contentHasher: ContentHashing,
            cacheGraphContentHasher: CacheGraphContentHashing,
            cacheStorageFactory: CacheStorageFactorying = Extension.cacheStorageFactory,
            configLoader: ConfigLoading = ConfigLoader(),
            scratchDirectoryPreparer: CacheWarmScratchDirectoryPreparing = CacheWarmScratchDirectoryPreparer(),
            foreignBuildOutputValidator: CacheWarmForeignBuildOutputValidating = CacheWarmForeignBuildOutputValidator(),
            commandRunner: CommandRunning = CommandRunner(),
            coverageBuildSourcesService: CoverageBuildSourcesService = CoverageBuildSourcesService(),
            rootDirectoryLocator: RootDirectoryLocating = RootDirectoryLocator()
        ) {
            self.configLoader = configLoader
            manifestLoader = ManifestLoader.current
            pluginService = PluginService()
            self.generatorFactory = generatorFactory
            self.cacheWarmGraphLinter = cacheWarmGraphLinter
            self.defaultConfigurationFetcher = defaultConfigurationFetcher
            self.xcodeBuildController = xcodeBuildController
            self.simulatorController = simulatorController
            self.xcodeProjectBuildDirectoryLocator = xcodeProjectBuildDirectoryLocator
            self.fileSystem = fileSystem
            self.contentHasher = contentHasher
            self.cacheGraphContentHasher = cacheGraphContentHasher
            self.cacheStorageFactory = cacheStorageFactory
            self.scratchDirectoryPreparer = scratchDirectoryPreparer
            self.foreignBuildOutputValidator = foreignBuildOutputValidator
            self.commandRunner = commandRunner
            self.coverageBuildSourcesService = coverageBuildSourcesService
            self.rootDirectoryLocator = rootDirectoryLocator
            buildOutputReclaimer = CacheWarmBuildOutputReclaimer(fileSystem: fileSystem)
        }

        // swiftlint:disable:next function_body_length
        public func run(
            path directory: String?,
            configuration: String?,
            targetsToBinaryCache: Set<String>,
            externalOnly: Bool,
            generateOnly: Bool,
            noUpload: Bool,
            cacheProfile: String?,
            scratchDirectory: String?,
            destination: CacheDestination = .all
        ) async throws {
            if destination != .all, Environment.current.isLegacyModuleCacheEnabled {
                throw CacheWarmCommandServiceError.restrictedDestinationRequiresModernCache
            }
            let path = try await Environment.current.pathRelativeToWorkingDirectory(directory)
            let scratchDirectoryPath: AbsolutePath?
            if let scratchDirectory {
                scratchDirectoryPath = try await Environment.current.pathRelativeToWorkingDirectory(scratchDirectory)
            } else {
                scratchDirectoryPath = nil
            }
            let scratchDirectoryMode = try await scratchDirectoryPreparer.prepare(path: scratchDirectoryPath)
            let config = try await configLoader.loadConfig(path: path)
            let cacheStorage = try await cacheStorageFactory.cacheStorageFallingBackToLocal(config: config)
            let requestedTargetsToBinaryCache = Set(targetsToBinaryCache.map { TargetQuery(stringLiteral: $0) })
            let resolvedCoverage = BinaryCacheCoverage.resolved(config: config)
            let generator = generatorFactory.binaryCacheWarmingPreload(
                config: config,
                targetsToBinaryCache: requestedTargetsToBinaryCache,
                coverage: resolvedCoverage
            )

            // The loading of the graph triggers the fetching of remote binaries into the local cache to speed up warming.
            // Because we only need to pull the binaries, we don't generate a project in this step.
            let graph = try await generator.load(path: path, options: config.project.generatedProject?.generationOptions)

            let requestedConfiguration = configuration
            let configuration = try defaultConfigurationFetcher.fetch(
                configuration: configuration,
                defaultConfiguration: config.project.generatedProject?.generationOptions.defaultConfiguration,
                graph: graph
            )
            let isReleaseConfiguration = graph.projects.values.flatMap(\.settings.configurations.keys)
                .first(where: { $0.name == configuration })?.variant == .release
            // Release binaries are never instrumented: a release warm fills the plain variant every command reads
            // for release.
            let coverage: BinaryCacheCoverage = isReleaseConfiguration ? .off : resolvedCoverage
            // The settings that build the repository's own targets with coverage counters, under the key a
            // run collecting coverage reads. Resolved before anything is built, so a checkout the coverage
            // couldn't be tied to fails the warm before it spends a build on it.
            let instrumentationSettings = try await instrumentationSettings(coverage: coverage == .on, path: path)

            // Lint
            try cacheWarmGraphLinter.lint(graph: graph)

            // Resolve the effective cache profile.
            // - When --cache-profile is specified, resolve it via the same logic as `tuist generate`.
            // - When --external-only is used (deprecated), map to the .onlyExternal profile.
            // - When neither is specified, default to .allPossible (cache everything) to preserve
            //   the original behavior of `tuist cache` without flags.
            // Note: includedTargets is [] because --targets filtering is applied separately below
            // in cacheableTargets(), not through the profile resolver.
            let profile: CacheProfile
            if let cacheProfile {
                let resolvedCacheProfileType = CacheProfileType(stringLiteral: cacheProfile)
                profile = try config.resolveCacheProfile(
                    ignoreBinaryCache: false,
                    includedTargets: [],
                    cacheProfile: resolvedCacheProfileType
                )
            } else if externalOnly {
                profile = .onlyExternal
            } else {
                profile = .allPossible
            }

            // Hash
            Logger.current.info("Hashing cacheable targets")

            let hashedGraph = try await cacheableTargets(
                for: graph,
                configuration: requestedConfiguration,
                config: config,
                requestedTargetsToBinaryCache: requestedTargetsToBinaryCache,
                cacheProfile: profile,
                cacheStorage: cacheStorage,
                coverage: coverage,
                sdkSelection: destination.sdkSelection
            )
            let cacheableTargets = hashedGraph.targetsToBuild

            try foreignBuildOutputValidator.validate(
                targets: cacheableTargets.map(\.0),
                scratchDirectory: scratchDirectoryMode
            )

            let cacheableTargetNames = Set(cacheableTargets.map(\.0.target.name))
            guard !cacheableTargets.isEmpty else {
                Logger.current.info("All cacheable targets are already cached")
                if !noUpload, !generateOnly {
                    try await republishIfNeeded(hashedGraph.localHits, cacheStorage: cacheStorage)
                }
                await logCacheWarmSummary()
                return
            }

            Logger.current
                .notice("Targets to be cached: \(cacheableTargetNames.sorted().joined(separator: ", "))")

            let plan = try await CacheWarmPlan.make(
                targets: cacheableTargets,
                fingerprints: hashedGraph.fingerprints,
                architectures: hashedGraph.architectures,
                sdkSelection: destination.sdkSelection,
                generateOnly: generateOnly,
                useSDKs: !Environment.current.isLegacyModuleCacheEnabled,
                storage: cacheStorage,
                preserving: Set(hashedGraph.localHits.keys.map(\.hash))
            )
            for batch in plan.batches {
                let targetsToBinaryCache = batch.targets.reduce(into: [Platform: Set<TargetQuery>]()) { acc, next in
                    for platform in next.0.target.supportedPlatforms {
                        if let variant = batch.variant, platform != variant.platform { continue }
                        acc[platform, default: []].insert(TargetQuery(stringLiteral: next.0.target.name))
                    }
                }
                let (projectPath, updatedGraph, _) = try await generatorFactory
                    .binaryCacheWarming(
                        config: config,
                        targetsToBinaryCache: targetsToBinaryCache,
                        configuration: configuration,
                        cacheStorage: cacheStorage,
                        targetHashes: hashedGraph.targetHashes,
                        coverage: coverage,
                        sdkSelection: batch.variant.map(BinaryCacheSDKSelection.variant) ?? .all
                    )
                    .generateWithGraph(path: path, options: config.project.generatedProject?.generationOptions)

                if generateOnly { continue }

                Logger.current.info("Building cacheable targets")
                let batchScratch: CacheWarmScratchDirectory
                if case let .callerOwned(path) = scratchDirectoryMode, let variant = batch.variant {
                    batchScratch = .callerOwned(path.appending(components: "sdks", variant.rawValue))
                } else {
                    batchScratch = scratchDirectoryMode
                }
                try await archive(
                    updatedGraph,
                    projectPath: projectPath,
                    configuration: configuration,
                    hashesByTargetToBeCached: batch.targets,
                    fingerprints: batch.fingerprints,
                    architectures: hashedGraph.architectures,
                    cacheStorage: noUpload ? try await cacheStorageFactory.cacheLocalStorage() : cacheStorage,
                    noUpload: noUpload,
                    isReleaseConfiguration: isReleaseConfiguration,
                    instrumentationSettings: instrumentationSettings,
                    scratchDirectory: batchScratch,
                    variant: batch.variant
                )
            }
            if generateOnly { return }

            if !noUpload {
                for hits in plan.localHits {
                    try await republishIfNeeded(hits, cacheStorage: cacheStorage)
                }
                try await republishIfNeeded(hashedGraph.localHits, cacheStorage: cacheStorage)
            }

            Logger.current.info(
                "Cache warming completed successfully",
                metadata: .success
            )

            await logCacheWarmSummary()
        }

        /// The xcodebuild settings of a warm with coverage (`InstrumentedBinaryCacheWarm`), empty without it.
        /// The checkout is located the way a `tuist test` run locates it for its coverage, so the paths the
        /// cached binaries record tie to the same root the run's own builds do.
        private func instrumentationSettings(coverage: Bool, path: AbsolutePath) async throws -> [String] {
            guard coverage else { return [] }
            guard let (root, _) = try await coverageBuildSourcesService.root(from: path) else {
                throw CacheWarmCommandServiceError.coverageWithoutProject(path)
            }
            let roots = UploadResultBundleService.rootSpellings(of: root, coveredFilePaths: [])
                .filter { $0 != InstrumentedBinaryCacheWarm.sourceRootPlaceholder }
            return InstrumentedBinaryCacheWarm.buildSettings(sourceRoots: InstrumentedBinaryCacheWarm.sourceRoots(roots))
        }

        /// The alias cached binaries record for the repository root in their debug information. Xcode 27's
        /// compilation-cache prefix mapping (`XcodeCachePrefixMappingWorkspaceMapper`) records the same one, so both
        /// builds read the same in every checkout, and the consumer's debugger maps it to its own root.
        static let debugPrefixMapAlias = "/^root"

        /// The root spellings to record as `/^root`, or none when the compilation cache already prefix-maps the
        /// root: its scanner rewrites every input path, and an absolute flag would put the checkout back in the key.
        private func debugPrefixMapRoots(graph: Graph) async throws -> [String] {
            guard !graph.projects.values.contains(where: {
                $0.settings.base["TUIST_PREFIX_MAPPING_ROOT_DIR"] != nil
            }) else { return [] }
            let root = try await rootDirectoryLocator.locate(from: graph.workspace.path)
                ?? graph.workspace.xcWorkspacePath.parentDirectory
            return InstrumentedBinaryCacheWarm.sourceRoots([root.pathString])
        }

        /// Debug-information-only prefix maps (`-debug-prefix-map`, `-fdebug-prefix-map`), which leave coverage
        /// mappings and code untouched. Command-line settings replace each other, so a coverage warm's flag settings
        /// gain a reference instead of being overridden.
        ///
        /// Static archives' objects would otherwise reference the warm's temporary `.pcm` files for Clang types
        /// (`-gmodules`, and Swift's breadcrumbs for imported Clang modules), which no consumer has: their types are
        /// embedded instead, as for any redistributed static archive.
        static func debugPrefixMapSettings(roots: [String], merging settings: [String]) -> [String] {
            guard !roots.isEmpty else { return settings }
            let swiftFlags = ["-no-clang-module-breadcrumbs"] + roots.map {
                "-debug-prefix-map \(SettingValue.quoted("\($0)=\(debugPrefixMapAlias)"))"
            }
            let cFlags = roots.map { SettingValue.quoted("-fdebug-prefix-map=\($0)=\(debugPrefixMapAlias)") }
            var settings = settings + [
                "CLANG_ENABLE_MODULE_DEBUGGING=NO",
                "TUIST_BINARY_CACHE_DEBUG_PREFIX_MAP_SWIFT_FLAGS=\(swiftFlags.joined(separator: " "))",
                "TUIST_BINARY_CACHE_DEBUG_PREFIX_MAP_CFLAGS=\(cFlags.joined(separator: " "))",
            ]
            for (setting, flags) in [
                ("OTHER_SWIFT_FLAGS", "SWIFT_FLAGS"), ("OTHER_CFLAGS", "CFLAGS"), ("OTHER_CPLUSPLUSFLAGS", "CFLAGS"),
            ] {
                let reference = " $(TUIST_BINARY_CACHE_DEBUG_PREFIX_MAP_\(flags))"
                if let index = settings.firstIndex(where: { $0.hasPrefix("\(setting)=") }) {
                    settings[index] += reference
                } else {
                    settings.append("\(setting)=$(inherited)\(reference)")
                }
            }
            return settings
        }

        private func republishIfNeeded(
            _ localHits: [CacheStorableItem: AbsolutePath],
            cacheStorage: CacheStoring
        ) async throws {
            do {
                try await cacheStorage.republishIfNeeded(localHits, cacheCategory: .binaries)
            } catch let error as CacheUploadError {
                throw CacheWarmCommandServiceError.uploadsFailed(
                    failures: error.failures,
                    storedCount: Set(localHits.keys).subtracting(error.failures.map(\.item)).count
                )
            }
        }

        /// Prints how cacheable targets were resolved during this run: how many were served from the
        /// remote cache, how many from the local cache, and how many were misses (i.e. built and stored).
        /// The counts are derived from the same cache metadata that gets posted to the server (e.g.
        /// `remote_cache_target_hits`), so they stay consistent with `tuist cache-run show` without
        /// requiring a server round-trip.
        private func logCacheWarmSummary() async {
            let cacheItems = await RunMetadataStorage.current.binaryCacheItems
                .values
                .flatMap(\.values)
            let remoteHits = cacheItems.filter { $0.source == .remote }.count
            let localHits = cacheItems.filter { $0.source == .local }.count
            let misses = cacheItems.filter { $0.source == .miss }.count
            Logger.current.info(
                "Cache warm summary: \(remoteHits) remote hits, \(localHits) local hits, \(misses) misses"
            )
        }

        private func archive(
            _ graph: Graph,
            projectPath: AbsolutePath,
            configuration: String,
            hashesByTargetToBeCached: [(GraphTarget, String)],
            fingerprints: [String: [String: String]],
            architectures: [String: [String: [String]]],
            cacheStorage: CacheStoring,
            noUpload _: Bool,
            isReleaseConfiguration: Bool,
            instrumentationSettings: [String],
            scratchDirectory: CacheWarmScratchDirectory,
            variant: BinaryCacheVariant?
        ) async throws {
            switch scratchDirectory {
            case .temporary:
                let compilationCacheCASArgument = try await compilationCacheCASArgument(scratchDirectory: nil)
                try await fileSystem.runInTemporaryDirectory(prefix: "CacheWarm") { temporaryDirectory in
                    do {
                        try await archive(
                            graph,
                            projectPath: projectPath,
                            configuration: configuration,
                            hashesByTargetToBeCached: hashesByTargetToBeCached,
                            fingerprints: fingerprints,
                            architectures: architectures,
                            cacheStorage: cacheStorage,
                            isReleaseConfiguration: isReleaseConfiguration,
                            instrumentationSettings: instrumentationSettings,
                            in: temporaryDirectory,
                            compilationCacheCASArgument: compilationCacheCASArgument,
                            variant: variant
                        )
                    } catch {
                        throw diskExhaustionError(for: error, scratchDirectory: temporaryDirectory) ?? error
                    }
                }
            case let .callerOwned(path):
                do {
                    try await archive(
                        graph,
                        projectPath: projectPath,
                        configuration: configuration,
                        hashesByTargetToBeCached: hashesByTargetToBeCached,
                        fingerprints: fingerprints,
                        architectures: architectures,
                        cacheStorage: cacheStorage,
                        isReleaseConfiguration: isReleaseConfiguration,
                        instrumentationSettings: instrumentationSettings,
                        in: path,
                        compilationCacheCASArgument: try await compilationCacheCASArgument(scratchDirectory: path),
                        variant: variant
                    )
                } catch {
                    throw diskExhaustionError(for: error, scratchDirectory: path) ?? error
                }
            }
        }

        /// Re-reports a failed warm as an out-of-disk failure when the scratch volume has nothing left.
        ///
        /// A warm keeps every destination's derived data, the assembled XCFrameworks and the copies the local
        /// cache stores on one volume, so it is the command most likely to exhaust it. What surfaces when that
        /// happens is whatever write lost the race — `error closing '…/Foo.o' for output: No space left on
        /// device`, or just `The Xcode build system has crashed` — and it never says which volume filled, which
        /// is why this has repeatedly been chased as a compiler or cache-integrity problem instead.
        ///
        /// Returns nil on a volume that still has room, so an ordinary build failure is reported as itself.
        private func diskExhaustionError(for error: Error, scratchDirectory: AbsolutePath) -> Error? {
            if case CacheWarmCommandServiceError.uploadsFailed = error { return nil }
            guard let space = VolumeSpace.read(at: scratchDirectory), space.isExhausted else { return nil }
            return CacheWarmCommandServiceError.diskExhausted(
                scratchDirectory: scratchDirectory,
                space: space,
                underlyingError: error
            )
        }

        // swiftlint:disable:next function_body_length
        private func archive(
            _ graph: Graph,
            projectPath: AbsolutePath,
            configuration: String,
            hashesByTargetToBeCached: [(GraphTarget, String)],
            fingerprints: [String: [String: String]],
            architectures: [String: [String: [String]]],
            cacheStorage: CacheStoring,
            isReleaseConfiguration: Bool,
            instrumentationSettings: [String],
            in scratchDirectory: AbsolutePath,
            compilationCacheCASArgument: XcodeBuildArgument,
            variant: BinaryCacheVariant?
        ) async throws {
            let binariesSchemes = graph.workspace.schemes
                .filter { $0.name.contains("Binaries-Cache") && $0.name != "Binaries-Cache-Catalyst" }
                .filter { !($0.buildAction?.targets ?? []).isEmpty }
                .map { (scheme: $0, cacheOutputType: CacheOutputType.xcframework) }

            let catalystScheme = graph.workspace.schemes
                .first { $0.name == "Binaries-Cache-Catalyst" && !($0.buildAction?.targets ?? []).isEmpty }

            let bundlesSchemes = graph.workspace.schemes
                .filter { $0.name.contains("Bundles-Cache") }
                .filter { !($0.buildAction?.targets ?? []).isEmpty }
                .map { (scheme: $0, cacheOutputType: CacheOutputType.bundle) }

            let macroSchemes = graph.workspace.schemes
                .filter { $0.name.contains("Macros-Cache") }
                .filter { !($0.buildAction?.targets ?? []).isEmpty }
                .map { (scheme: $0, cacheOutputType: CacheOutputType.xcframework) }

            let debugPrefixMapRoots = try await debugPrefixMapRoots(graph: graph)
            let instrumentationSettings = Self.debugPrefixMapSettings(
                roots: debugPrefixMapRoots,
                merging: instrumentationSettings
            )
            let debugPrefixMappings = debugPrefixMapRoots.map { [Self.debugPrefixMapAlias: $0] }

            var artifactsToStore: [CacheGraphTargetBuiltArtifact] = []
            let derivedDataPath = scratchDirectory.appending(component: "derived-data")
            try await fileSystem.makeDirectory(at: derivedDataPath)

            let xcodebuildTarget = XcodeBuildTarget(with: projectPath)

            // Products directories that must survive the reclaim each destination's build is followed by.
            //
            // The configuration's own directory always does: it is where host products land — macro plugins
            // and other build tools that every destination, not just the macOS one, links against — and it
            // is also where the macro pass looks for what it built. It is the last destination built anyway,
            // so keeping it costs nothing at the point where disk usage peaks.
            //
            // The bundle pass then adds the directory it builds into, because it reads its artifacts straight
            // out of derived data rather than from the scratch `artifacts/` tree.
            var reservedProductsDirectoryNames: Set<String> = [configuration]
            for (scheme, _) in bundlesSchemes {
                guard let platform = Platform.allCases.first(where: { scheme.name.hasSuffix($0.caseValue) })
                else { continue }
                reservedProductsDirectoryNames.insert(productsDirectory(platform: platform, configuration: configuration))
            }

            var debuggingMetadata: [GraphTarget: CachedModuleDebuggingMetadata] = [:]
            for (target, _) in hashesByTargetToBeCached
                where target.target.isXCFrameworkCacheableProduct && target.target.foreignBuild == nil
            {
                debuggingMetadata[target] = try await CachedModuleDebuggingMetadata.capture(
                    target: target,
                    fileSystem: fileSystem
                )
            }

            var binaryArtifactDirectories: [Platform: Set<AbsolutePath>] = [:]
            for (scheme, _) in binariesSchemes where variant != .catalyst {
                try await buildBinarySchemes(
                    scheme,
                    configuration: configuration,
                    xcodebuildTarget: xcodebuildTarget,
                    graph: graph,
                    binaryArtifactDirectories: &binaryArtifactDirectories,
                    scratchDirectory: scratchDirectory,
                    derivedDataPath: derivedDataPath,
                    isReleaseConfiguration: isReleaseConfiguration,
                    compilationCacheCASArgument: compilationCacheCASArgument,
                    instrumentationSettings: instrumentationSettings,
                    reservedProductsDirectoryNames: reservedProductsDirectoryNames,
                    variant: variant
                )
            }

            if let catalystScheme, variant == nil || variant == .catalyst {
                try await buildCatalystScheme(
                    catalystScheme,
                    configuration: configuration,
                    xcodebuildTarget: xcodebuildTarget,
                    binaryArtifactDirectories: &binaryArtifactDirectories,
                    scratchDirectory: scratchDirectory,
                    derivedDataPath: derivedDataPath,
                    isReleaseConfiguration: isReleaseConfiguration,
                    compilationCacheCASArgument: compilationCacheCASArgument,
                    instrumentationSettings: instrumentationSettings,
                    reservedProductsDirectoryNames: reservedProductsDirectoryNames
                )
            }

            for (scheme, _) in bundlesSchemes {
                artifactsToStore.append(contentsOf: try await buildBundles(
                    scheme,
                    configuration: configuration,
                    xcodebuildTarget: xcodebuildTarget,
                    derivedDataPath: derivedDataPath,
                    cacheableTargets: hashesByTargetToBeCached,
                    compilationCacheCASArgument: compilationCacheCASArgument
                ))
            }

            for (scheme, _) in macroSchemes {
                artifactsToStore.append(contentsOf: try await buildMacros(
                    scheme,
                    configuration: configuration,
                    xcodebuildTarget: xcodebuildTarget,
                    derivedDataPath: derivedDataPath,
                    cacheableTargets: hashesByTargetToBeCached,
                    scratchDirectory: scratchDirectory,
                    compilationCacheCASArgument: compilationCacheCASArgument
                ))
            }

            Logger.current.info("Creating XCFrameworks", metadata: .section)
            artifactsToStore.append(contentsOf: try await buildXCFrameworks(
                cacheableTargets: hashesByTargetToBeCached,
                binaryArtifactDirectories: binaryArtifactDirectories,
                scratchDirectory: scratchDirectory,
                debuggingMetadata: debuggingMetadata,
                debugPrefixMappings: debugPrefixMappings
            ))

            artifactsToStore.append(contentsOf: try await collectForeignBuildArtifacts(
                cacheableTargets: hashesByTargetToBeCached,
                scratchDirectory: scratchDirectory
            ))

            Logger.current.info("Storing binaries to speed up workflows", metadata: .section)

            let successfullyStoredTargets: [CacheStorableTarget]
            do {
                successfullyStoredTargets = try await store(
                    artifactsToStore,
                    fingerprints: fingerprints,
                    architectures: architectures,
                    cacheStorage: cacheStorage,
                    scratchDirectory: scratchDirectory,
                    requiresSDKSlices: variant != nil
                )
            } catch let error as CacheUploadError {
                let targets = Set(artifactsToStore.map { CacheStorableItem(name: $0.graphTarget.target.name, hash: $0.hash) })
                throw CacheWarmCommandServiceError.uploadsFailed(
                    failures: error.failures,
                    storedCount: targets.subtracting(error.failures.map(\.item)).count
                )
            }

            let targetsStored = successfullyStoredTargets.map(\.name).sorted().joined(separator: ", ")
            if successfullyStoredTargets.isEmpty {
                Logger.current.info("No targets were stored")
            } else if successfullyStoredTargets.count == 1 {
                Logger.current.info("\(successfullyStoredTargets.count) target stored: \(targetsStored)")
            } else {
                Logger.current.info("\(successfullyStoredTargets.count) targets stored: \(targetsStored)")
            }
        }

        /// A caller-owned directory keeps the compilation cache inside the requested boundary and outlives
        /// the build. The temporary mode uses the machine's shared directory so asynchronous uploads do not
        /// race the temporary directory's removal.
        ///
        /// `TUIST_COMPILATION_CACHE_CAS_PATH` wins over both, because it names a durable store the
        /// environment already keeps. The argument is a command-line build setting, so an
        /// `XCODE_XCCONFIG_FILE` or `-xcconfig` that sets `COMPILATION_CACHE_CAS_PATH` outranks it and the
        /// build keeps that xcconfig's store, as it does on a Tuist runner.
        private func compilationCacheCASArgument(scratchDirectory: AbsolutePath?) async throws -> XcodeBuildArgument {
            let durableStore = Environment.current.variables["TUIST_COMPILATION_CACHE_CAS_PATH"]
                .flatMap { raw -> AbsolutePath? in
                    guard !raw.isEmpty else { return nil }
                    return try? AbsolutePath(validating: raw)
                }
            let casPath = if let durableStore {
                durableStore
            } else if let scratchDirectory {
                scratchDirectory.appending(component: "CompilationCache.noindex")
            } else {
                try await Environment.current.derivedDataDirectory()
                    .appending(component: "CompilationCache.noindex")
            }
            return .xcarg("COMPILATION_CACHE_CAS_PATH", casPath.pathString)
        }

        private func productsDirectory(
            platform: Platform,
            configuration: String,
            destination: Destination = .simulator,
            isMacCatalystVariant: Bool = false
        ) -> String {
            guard platform != .macOS else {
                return configuration
            }
            if isMacCatalystVariant {
                return "\(configuration)-maccatalyst"
            }
            switch destination {
            case .simulator:
                return "\(configuration)-\(platform.xcodeSimulatorSDK!)"
            case .device:
                return "\(configuration)-\(platform.xcodeDeviceSDK)"
            }
        }

        private func buildMacros(
            _ scheme: Scheme,
            configuration: String,
            xcodebuildTarget: XcodeBuildTarget,
            derivedDataPath: AbsolutePath,
            cacheableTargets: [(GraphTarget, String)],
            scratchDirectory: AbsolutePath,
            compilationCacheCASArgument: XcodeBuildArgument
        ) async throws -> [CacheGraphTargetBuiltArtifact] {
            Logger.current.notice("Building scheme \(scheme.name)", metadata: .subsection)
            let arguments: [XcodeBuildArgument] = [
                .xcarg("SKIP_INSTALL", "NO"),
                .configuration(configuration),
                .xcarg("ONLY_ACTIVE_ARCH", "NO"),
                .xcarg("CODE_SIGN_IDENTITY", ""),
                .xcarg("CODE_SIGN_ENTITLEMENTS", ""),
                .xcarg("CODE_SIGNING_ALLOWED", "NO"),
                .xcarg("CODE_SIGNING_REQUIRED", "NO"),
                .xcarg("SYMROOT", derivedDataPath.appending(components: ["Build", "Products"]).pathString),
                compilationCacheCASArgument,
            ]
            try await build(
                xcodebuildTarget,
                scheme: scheme.name,
                derivedDataPath: derivedDataPath,
                arguments: arguments
            )

            var macrosToStore: [CacheGraphTargetBuiltArtifact] = []

            for macro in cacheableTargets.filter({ $0.0.target.product == .macro }) {
                let macroPath = derivedDataPath.appending(components: [
                    "Build",
                    "Products",
                    configuration,
                    macro.0.target.productName,
                ])
                guard try await fileSystem.exists(macroPath) else { continue }
                // This will help us identify in the storage whether an executable represents or not a macro.
                let macroWithExtension = scratchDirectory.appending(component: "\(macroPath.basename).macro")
                try await fileSystem.copy(macroPath, to: macroWithExtension)
                macrosToStore.append(CacheGraphTargetBuiltArtifact(
                    type: .macro,
                    graphTarget: macro.0,
                    hash: macro.1,
                    path: macroWithExtension,
                    metadata: .init()
                ))
            }

            return macrosToStore
        }

        private func buildBundles(
            _ scheme: Scheme,
            configuration: String,
            xcodebuildTarget: XcodeBuildTarget,
            derivedDataPath: AbsolutePath,
            cacheableTargets: [(GraphTarget, String)],
            compilationCacheCASArgument: XcodeBuildArgument
        ) async throws -> [CacheGraphTargetBuiltArtifact] {
            var bundlesToStore: [CacheGraphTargetBuiltArtifact] = []

            Logger.current.notice("Building scheme \(scheme.name)", metadata: .subsection)

            let platform = Platform.allCases.first { scheme.name.hasSuffix($0.caseValue) }!

            var arguments: [XcodeBuildArgument] = [
                .xcarg("SKIP_INSTALL", "NO"),
                .xcarg("ONLY_ACTIVE_ARCH", "NO"),
                .xcarg("CODE_SIGN_IDENTITY", ""),
                .xcarg("CODE_SIGN_ENTITLEMENTS", ""),
                .xcarg("CODE_SIGNING_ALLOWED", "NO"),
                .xcarg("CODE_SIGNING_REQUIRED", "NO"),
                .configuration(configuration),
                .xcarg("SYMROOT", derivedDataPath.appending(components: ["Build", "Products"]).pathString),
                compilationCacheCASArgument,
            ]
            // We currently skip building for maccatalyst as we prefer to generate a bundle for iOS instead.
            // iOS bundles should be compatible with maccatalyst ones
//        let macCatalystSupportedTargets = macCatalystTargets(graph: graph, scheme: scheme)
//        let buildsForMacCatalyst = buildsForMacCatalyst(graph: graph, scheme: scheme)
//        if platform == .iOS, !macCatalystSupportedTargets.isEmpty, buildsForMacCatalyst {
//            arguments.append(.destination("platform=macOS,variant=Mac Catalyst"))
//        }
            if platform.hasSimulators {
                arguments.append(.destination("generic/platform=\(platform.caseValue) Simulator"))
            } else if platform == .macOS {
                // no arguments added
            } else {
                arguments.append(.destination("generic/platform=\(platform.caseValue)"))
            }
            try await build(
                xcodebuildTarget,
                scheme: scheme.name,
                derivedDataPath: derivedDataPath,
                arguments: arguments
            )

            let bundleProductsDirectory = derivedDataPath
                .appending(
                    try RelativePath(
                        validating: "Build/Products/\(productsDirectory(platform: platform, configuration: configuration))"
                    )
                )
            let bundlePlatformNormalizer = CachedBundlePlatformNormalizer(fileSystem: fileSystem)
            for bundle in cacheableTargets.filter({ $0.0.target.product == .bundle }) {
                let bundlePath = bundleProductsDirectory.appending(component: bundle.0.target.productNameWithExtension)
                guard try await fileSystem.exists(bundlePath) else { continue }
                // A bundle that builds for several platforms is built by each platform's scheme, and stored once per
                // platform so one platform's build doesn't replace another's.
                let hash: String
                if let platformHashes = bundle.0.target.cachedBundlePlatformHashes(targetHash: bundle.1) {
                    guard let platformHash = platformHashes[platform] else { continue }
                    hash = platformHash
                } else {
                    hash = bundle.1
                }
                // Bundles are built for the simulator SDK, so their Info.plist carries
                // CFBundleSupportedPlatforms = [iPhoneSimulator]. Left in place, a device archive that
                // embeds the cached bundle is rejected by App Store Connect with error 90542. Removing
                // the key normalizes the bundle for both device and simulator consumers.
                try await bundlePlatformNormalizer.normalize(bundleAt: bundlePath)
                bundlesToStore.append(CacheGraphTargetBuiltArtifact(
                    type: .bundle,
                    graphTarget: bundle.0,
                    hash: hash,
                    path: bundlePath,
                    metadata: .init()
                ))
            }

            return bundlesToStore
        }

        private func buildXCFrameworks(
            cacheableTargets: [(GraphTarget, String)],
            binaryArtifactDirectories: [Platform: Set<AbsolutePath>],
            scratchDirectory: AbsolutePath,
            debuggingMetadata: [GraphTarget: CachedModuleDebuggingMetadata],
            debugPrefixMappings: [[String: String]]
        ) async throws -> [CacheGraphTargetBuiltArtifact] {
            let cacheableTargets = cacheableTargets.filter {
                $0.0.target.isXCFrameworkCacheableProduct && !$0.0.target.isAggregate
            }

            // Each XCFramework is created from already-built framework slices and written to a
            // target-specific output path, so the operations are independent. We run them with
            // bounded concurrency to cut the wall-clock time of this phase on projects with many
            // cacheable targets, while keeping the input order so artifact storage stays deterministic.
            let built: [CacheGraphTargetBuiltArtifact] = try await cacheableTargets.concurrentCompactMap(
                maxConcurrentTasks: Self.maxConcurrentXCFrameworkCreations
            ) { cacheableTarget in
                let platforms = Array(cacheableTarget.0.target.supportedPlatforms)
                let platformBinaryArtifacts = platforms.flatMap { Array(binaryArtifactDirectories[$0, default: Set()]) }
                let slices: [XCFrameworkSlice]
                do {
                    slices = try await platformBinaryArtifacts.concurrentCompactMap { artifactDirectory -> XCFrameworkSlice? in
                        let artifactPath = artifactDirectory.appending(
                            components: [cacheableTarget.0.target.productNameWithExtension]
                        )
                        guard try await fileSystem.exists(artifactPath) else { return nil }
                        let debugSymbolsPath = artifactDirectory.appending(
                            component: "\(cacheableTarget.0.target.productNameWithExtension).dSYM"
                        )
                        let exportedHeaders = try await SwiftPackageHeadersExporter(fileSystem: fileSystem).export(
                            target: cacheableTarget.0.target, artifact: artifactPath
                        )
                        let publicHeaders: AbsolutePath?
                        if let exportedHeaders {
                            publicHeaders = exportedHeaders
                        } else {
                            publicHeaders = try await libraryPublicHeadersPath(
                                for: cacheableTarget.0.target, artifactDirectory: artifactDirectory
                            )
                        }
                        return XCFrameworkSlice(
                            artifactPath: artifactPath,
                            publicHeadersPath: publicHeaders,
                            debugSymbolsPath: try await fileSystem.exists(debugSymbolsPath) ? debugSymbolsPath : nil
                        )
                    }
                } catch let error as SwiftPackageHeadersExportError {
                    AlertController.current.warning(.alert(
                        "Skipping \(cacheableTarget.0.target.name): \(error.localizedDescription)"
                    ))
                    return nil
                }

                let xcframeworkPath = scratchDirectory.appending(components: [
                    "xcframeworks",
                    "\(cacheableTarget.0.target.name).xcframework",
                ])

                let xcodebuildArguments = slices.flatMap {
                    $0.createXCFrameworkArguments(product: cacheableTarget.0.target.product)
                }

                Logger.current.info("Creating XCFramework for \(cacheableTarget.0.target.name)", metadata: .section)

                try await xcodeBuildController.createXCFramework(
                    arguments: xcodebuildArguments,
                    output: xcframeworkPath
                )

                if let metadata = debuggingMetadata[cacheableTarget.0],
                   try await !writeDebuggingMetadata(
                       metadata, target: cacheableTarget.0, artifact: xcframeworkPath,
                       productsDirectories: Set(platformBinaryArtifacts),
                       debugPrefixMappings: debugPrefixMappings
                   )
                { return nil }

                // Embed App Intents metadata if available.
                // For static frameworks, appintentsmetadataprocessor writes a .appintents bundle
                // as a sibling to the .framework in the build products directory. We copy the
                // Metadata.appintents directory into each framework slice of the xcframework so
                // the app target's AppIntentsSSUTraining phase can discover it.
                // We derive the .appintents name from productNameWithExtension (which respects
                // PRODUCT_NAME build setting overrides) to stay consistent with how the framework
                // artifact itself is resolved.
                let resolvedProductName = cacheableTarget.0.target.productNameWithExtension
                    .replacingOccurrences(of: ".framework", with: "")
                let appIntentsBundleName = "\(resolvedProductName).appintents"
                for artifactDir in Set(platformBinaryArtifacts) {
                    let metadataSource = artifactDir.appending(
                        components: [appIntentsBundleName, "Metadata.appintents"]
                    )
                    guard try await fileSystem.exists(metadataSource) else { continue }
                    let frameworkSlices = try await fileSystem.glob(
                        directory: xcframeworkPath,
                        include: ["*/*.framework"]
                    ).collect()
                    for slice in frameworkSlices {
                        try await fileSystem.copy(
                            metadataSource,
                            to: slice.appending(component: "Metadata.appintents")
                        )
                    }
                    break
                }

                return CacheGraphTargetBuiltArtifact(
                    type: .xcframework,
                    graphTarget: cacheableTarget.0,
                    hash: cacheableTarget.1,
                    path: xcframeworkPath,
                    metadata: .init()
                )
            }
            let skipped = Set(cacheableTargets.map(\.0.target.name)).subtracting(built.map(\.graphTarget.target.name))
            if !skipped.isEmpty {
                let names = skipped.sorted().joined(separator: ", ")
                AlertController.current.warning(.alert(
                    "\(skipped.count) of \(cacheableTargets.count) built targets were not stored and keep building from source: \(names)"
                ))
            }
            return built
        }

        func writeDebuggingMetadata(
            _ metadata: CachedModuleDebuggingMetadata,
            target: GraphTarget,
            artifact: AbsolutePath,
            productsDirectories: Set<AbsolutePath>,
            debugPrefixMappings: [[String: String]] = []
        ) async throws -> Bool {
            try Task.checkCancellation()
            let current = try await CachedModuleDebuggingMetadata.capture(
                target: target, fileSystem: fileSystem, validateGeneratedSources: true
            )
            guard metadata == current else {
                throw CacheWarmCommandServiceError.sourcesChangedDuringBuild(target: target.target.name)
            }
            if target.target.sources.contains(where: { $0.contentHashIsPlaceholder == true }) {
                AlertController.current.warning(.alert(
                    "Skipping \(target.target.name): script-generated source contents cannot be verified before the consumer builds them."
                ))
                return false
            }
            do {
                let info = try PropertyListDecoder().decode(
                    XCFrameworkInfoPlist.self,
                    from: await fileSystem.readFile(at: artifact.appending(component: "Info.plist"))
                )
                guard !info.libraries.isEmpty else {
                    throw DebuggingMetadataError.unavailableSymbols("The XCFramework contains no library slices")
                }
                var prefixMappings = debugPrefixMappings
                for directory in productsDirectories.sorted() {
                    let prefixMap = directory.appending(
                        components: "tuist-prefix-maps", "\(target.project.xcodeProjPath.basenameWithoutExt).build",
                        "\(target.target.name).build.json"
                    )
                    if try await fileSystem.exists(prefixMap) {
                        prefixMappings.append(try JSONDecoder().decode(
                            [String: String].self, from: await fileSystem.readFile(at: prefixMap)
                        ))
                    }
                }
                for library in info.libraries {
                    let slice = artifact.appending(component: library.identifier)
                    var inputs = try await fileSystem.glob(
                        directory: slice, include: ["dSYMs/*.dSYM/Contents/Resources/DWARF/*"]
                    ).collect()
                    let linkedDebugSymbols = !inputs.isEmpty
                    if inputs.isEmpty {
                        let product = slice.appending(library.path)
                        inputs =
                            [product.extension == "framework" ? product
                                .appending(component: product.basenameWithoutExt) : product]
                    }
                    func dwarfdump(_ arguments: [String]) async throws -> String {
                        do {
                            return try await commandRunner.capture(
                                arguments: ["/usr/bin/xcrun", "dwarfdump"] + arguments + inputs.map(\.pathString)
                            )
                        } catch {
                            try Task.checkCancellation()
                            if error is CancellationError { throw error }
                            throw DebuggingMetadataError.unavailableSymbols(error.localizedDescription)
                        }
                    }
                    let output = metadata.sources.isEmpty ? "" : try await dwarfdump(["--show-sources"])
                    let debugSources = Set(output.split(whereSeparator: \.isNewline).map(String.init)
                        .filter { $0.hasPrefix("/") })
                    let recorded: CachedModuleDebuggingMetadata
                    do {
                        recorded = try await metadata.recording(
                            debugSources: debugSources, prefixMappings: prefixMappings,
                            linkedDebugSymbols: linkedDebugSymbols,
                            staticBinary: target.target.product.isStatic && !linkedDebugSymbols ? inputs.first : nil,
                            fileSystem: fileSystem
                        )
                    } catch DebuggingMetadataError.missingSources where !linkedDebugSymbols {
                        // An object compiled from sources without code keeps their compile unit but lists no
                        // line-table source, so only its compile unit names show the symbols are present.
                        let units = try await dwarfdump(["--debug-info", "--recurse-depth=0"])
                        recorded = try await metadata.recording(
                            debugSources: debugSources, prefixMappings: prefixMappings,
                            compileUnits: Set(units.split(whereSeparator: \.isNewline).compactMap { line in
                                let name = line.trimmingCharacters(in: .whitespaces)
                                guard name.hasPrefix("DW_AT_name"), let start = name.firstIndex(of: "\"") else { return nil }
                                let path = name[name.index(after: start)...].dropLast(2)
                                return path.hasPrefix("/") ? String(path) : nil
                            }),
                            fileSystem: fileSystem
                        )
                    }
                    try await fileSystem.writeAsJSON(
                        recorded, at: slice.appending(component: CachedModuleDebuggingMetadata.fileName)
                    )
                }
                return true
            } catch {
                try Task.checkCancellation()
                guard error is DebuggingMetadataError || error is DecodingError else { throw error }
                AlertController.current.warning(.alert(
                    "Skipping \(target.target.name): portable debug information could not be recorded: \(error.localizedDescription)"
                ))
                return false
            }
        }

        private func libraryPublicHeadersPath(
            for target: Target,
            artifactDirectory: AbsolutePath
        ) async throws -> AbsolutePath? {
            guard [.staticLibrary, .dynamicLibrary].contains(target.product),
                  let publicHeaders = target.headers?.public,
                  !publicHeaders.isEmpty
            else { return nil }

            let builtHeadersPath = artifactDirectory.appending(components: "usr", "local", "include")
            if try await fileSystem.exists(builtHeadersPath, isDirectory: true) {
                return builtHeadersPath
            }

            return publicHeaders
                .map(\.parentDirectory)
                .reduce(publicHeaders[0].parentDirectory) { commonAncestor, headerDirectory in
                    commonAncestor.commonAncestor(with: headerDirectory)
                }
        }

        private func collectForeignBuildArtifacts(
            cacheableTargets: [(GraphTarget, String)],
            scratchDirectory: AbsolutePath
        ) async throws -> [CacheGraphTargetBuiltArtifact] {
            let foreignBuildTargets = cacheableTargets.filter { $0.0.target.foreignBuild != nil }
            guard !foreignBuildTargets.isEmpty else { return [] }

            Logger.current.info("Collecting foreign build artifacts", metadata: .section)

            var artifacts: [CacheGraphTargetBuiltArtifact] = []
            for (graphTarget, hash) in foreignBuildTargets {
                guard let foreignBuild = graphTarget.target.foreignBuild else { continue }
                let outputPath = foreignBuild.output.path
                guard try await fileSystem.exists(outputPath) else {
                    Logger.current
                        .warning("Foreign build artifact not found at \(outputPath.pathString) for \(graphTarget.target.name)")
                    continue
                }

                let destinationPath = scratchDirectory.appending(component: outputPath.basename)
                try await fileSystem.copy(outputPath, to: destinationPath)

                artifacts.append(CacheGraphTargetBuiltArtifact(
                    type: .xcframework,
                    graphTarget: graphTarget,
                    hash: hash,
                    path: destinationPath,
                    metadata: .init()
                ))
            }

            return artifacts
        }

        // swiftlint:disable:next function_body_length
        private func buildBinarySchemes(
            _ scheme: Scheme,
            configuration: String,
            xcodebuildTarget: XcodeBuildTarget,
            graph _: Graph,
            binaryArtifactDirectories: inout [Platform: Set<AbsolutePath>],
            scratchDirectory: AbsolutePath,
            derivedDataPath: AbsolutePath,
            isReleaseConfiguration: Bool,
            compilationCacheCASArgument: XcodeBuildArgument,
            instrumentationSettings: [String],
            reservedProductsDirectoryNames: Set<String>,
            variant: BinaryCacheVariant?
        ) async throws {
            let platform = Platform.allCases.first { scheme.name.hasSuffix($0.caseValue) }!
            let platformArtifactsDirectory = scratchDirectory.appending(components: ["artifacts", "\(platform.caseValue)"])

            try await fileSystem.makeDirectory(at: platformArtifactsDirectory)

            // Simulator
            if platform.hasSimulators, variant == nil || variant == .iosSimulator {
                let simulatorArtifactsDirectory = platformArtifactsDirectory.appending(component: "simulator")
                try await fileSystem.makeDirectory(at: simulatorArtifactsDirectory)

                Logger.current.info("Building scheme \(scheme.name) for the simulator", metadata: .section)
                try await build(
                    xcodebuildTarget,
                    scheme: scheme.name,
                    derivedDataPath: derivedDataPath,
                    arguments: [
                        .destination("generic/platform=\(platform.caseValue) Simulator"),
                        .xcarg("SKIP_INSTALL", "NO"),
                        Self.debugInformationFormat,
                        Self.debugSymbols,
                        .xcarg("STRIP_INSTALLED_PRODUCT", "YES"),
                        .xcarg("SWIFT_SERIALIZE_DEBUGGING_OPTIONS", "NO"),
                        .xcarg("ONLY_ACTIVE_ARCH", "NO"),
                        .xcarg("CODE_SIGN_IDENTITY", ""),
                        .xcarg("CODE_SIGN_ENTITLEMENTS", ""),
                        .xcarg("CODE_SIGNING_ALLOWED", "NO"),
                        .xcarg("CODE_SIGNING_REQUIRED", "NO"),
                        .xcarg("COMPILER_INDEX_STORE_ENABLE", "NO"),
                        .configuration(configuration),
                        .xcarg("SYMROOT", derivedDataPath.appending(components: ["Build", "Products"]).pathString),
                        compilationCacheCASArgument,
                        // To prevent the rejection when publishing on the App Store
                        // https://developer.apple.com/library/archive/qa/qa1964/_index.html
                    ] + (isReleaseConfiguration ? [
                        .xcarg("GCC_INSTRUMENT_PROGRAM_FLOW_ARCS", "NO"),
                        .xcarg("CLANG_ENABLE_CODE_COVERAGE", "NO"),
                    ] : []),
                    passthroughArguments: instrumentationSettings
                )

                let productsDirectoryName = productsDirectory(
                    platform: platform,
                    configuration: configuration,
                    destination: .simulator
                )
                let productsDirectory = derivedDataPath
                    .appending(
                        // swiftlint:disable:next force_try
                        try RelativePath(validating: "Build/Products/\(productsDirectoryName)")
                    )
                try await copyDerivedDataArtifacts(
                    into: simulatorArtifactsDirectory,
                    productsDirectory: productsDirectory,
                    platform: platform,
                    binaryArtifactDirectories: &binaryArtifactDirectories
                )
                await buildOutputReclaimer.reclaim(
                    derivedDataPath: derivedDataPath,
                    productsDirectoryName: productsDirectoryName,
                    reservedProductsDirectoryNames: reservedProductsDirectoryNames
                )
            }

            if variant == .iosSimulator { return }

            // Device
            Logger.current.info("Building scheme \(scheme.name) for device", metadata: .section)

            let deviceArtifactsDirectory = platformArtifactsDirectory.appending(component: "device")
            try await fileSystem.makeDirectory(at: deviceArtifactsDirectory)

            var deviceArguments: [XcodeBuildArgument] = [
                .xcarg("SKIP_INSTALL", "NO"),
                Self.debugInformationFormat,
                Self.debugSymbols,
                .xcarg("STRIP_INSTALLED_PRODUCT", "YES"),
                .xcarg("SWIFT_SERIALIZE_DEBUGGING_OPTIONS", "NO"),
                .xcarg("ONLY_ACTIVE_ARCH", "NO"),
                .xcarg("CODE_SIGN_IDENTITY", ""),
                .xcarg("CODE_SIGN_ENTITLEMENTS", ""),
                .xcarg("CODE_SIGNING_ALLOWED", "NO"),
                .xcarg("CODE_SIGNING_REQUIRED", "NO"),
                .xcarg("COMPILER_INDEX_STORE_ENABLE", "NO"),
                .configuration(configuration),
                .xcarg("SYMROOT", derivedDataPath.appending(components: ["Build", "Products"]).pathString),
                compilationCacheCASArgument,
                // To prevent the rejection when publishing on the App Store
                // https://developer.apple.com/library/archive/qa/qa1964/_index.html
            ] + (isReleaseConfiguration ? [
                .xcarg("GCC_INSTRUMENT_PROGRAM_FLOW_ARCS", "NO"),
                .xcarg("CLANG_ENABLE_CODE_COVERAGE", "NO"),
            ] : [])
            // A toolchain path on the build machine never resolves on a device, so only Mac slices, which local
            // tests may load, keep it outside Release.
            if isReleaseConfiguration || platform != .macOS {
                deviceArguments.append(Self.omitToolchainRunpaths)
            }
            if platform == .macOS {
                deviceArguments.append(contentsOf: [
                    .xcarg("ONLY_ACTIVE_ARCH", "NO"),
                ])
            } else {
                deviceArguments.append(.destination("generic/platform=\(platform.caseValue)"))
            }

            try await build(
                xcodebuildTarget,
                scheme: scheme.name,
                derivedDataPath: derivedDataPath,
                arguments: deviceArguments,
                passthroughArguments: instrumentationSettings
            )

            let productsDirectoryName = productsDirectory(
                platform: platform,
                configuration: configuration,
                destination: .device
            )
            let productsDirectory = derivedDataPath
                .appending(
                    // swiftlint:disable:next force_try
                    try RelativePath(validating: "Build/Products/\(productsDirectoryName)")
                )

            try await copyDerivedDataArtifacts(
                into: deviceArtifactsDirectory,
                productsDirectory: productsDirectory,
                platform: platform,
                binaryArtifactDirectories: &binaryArtifactDirectories
            )
            await buildOutputReclaimer.reclaim(
                derivedDataPath: derivedDataPath,
                productsDirectoryName: productsDirectoryName,
                reservedProductsDirectoryNames: reservedProductsDirectoryNames
            )
        }

        private func buildCatalystScheme(
            _ scheme: Scheme,
            configuration: String,
            xcodebuildTarget: XcodeBuildTarget,
            binaryArtifactDirectories: inout [Platform: Set<AbsolutePath>],
            scratchDirectory: AbsolutePath,
            derivedDataPath: AbsolutePath,
            isReleaseConfiguration: Bool,
            compilationCacheCASArgument: XcodeBuildArgument,
            instrumentationSettings: [String],
            reservedProductsDirectoryNames: Set<String>
        ) async throws {
            let platformArtifactsDirectory = scratchDirectory.appending(components: ["artifacts", "iOS"])
            try await fileSystem.makeDirectory(at: platformArtifactsDirectory)

            Logger.current.info("Building scheme \(scheme.name) for Mac Catalyst", metadata: .section)

            let macCatalystArtifactsDirectory = platformArtifactsDirectory.appending(component: "mac-catalyst")
            try await fileSystem.makeDirectory(at: macCatalystArtifactsDirectory)

            try await build(
                xcodebuildTarget,
                scheme: scheme.name,
                derivedDataPath: derivedDataPath,
                arguments: [
                    .destination("generic/platform=macOS,variant=Mac Catalyst"),
                    .xcarg("SKIP_INSTALL", "NO"),
                    Self.debugInformationFormat,
                    Self.debugSymbols,
                    .xcarg("STRIP_INSTALLED_PRODUCT", "YES"),
                    .xcarg("SWIFT_SERIALIZE_DEBUGGING_OPTIONS", "NO"),
                    .xcarg("ONLY_ACTIVE_ARCH", "NO"),
                    .xcarg("CODE_SIGN_IDENTITY", ""),
                    .xcarg("CODE_SIGN_ENTITLEMENTS", ""),
                    .xcarg("CODE_SIGNING_ALLOWED", "NO"),
                    .xcarg("CODE_SIGNING_REQUIRED", "NO"),
                    .xcarg("COMPILER_INDEX_STORE_ENABLE", "NO"),
                    .configuration(configuration),
                    .xcarg("SYMROOT", derivedDataPath.appending(components: ["Build", "Products"]).pathString),
                    compilationCacheCASArgument,
                ] + (isReleaseConfiguration ? [
                    .xcarg("GCC_INSTRUMENT_PROGRAM_FLOW_ARCS", "NO"),
                    .xcarg("CLANG_ENABLE_CODE_COVERAGE", "NO"),
                    Self.omitToolchainRunpaths,
                ] : []),
                passthroughArguments: instrumentationSettings
            )

            let productsDirectoryName = productsDirectory(
                platform: .iOS,
                configuration: configuration,
                destination: .device,
                isMacCatalystVariant: true
            )
            let productsDirectory = derivedDataPath
                .appending(try RelativePath(validating: "Build/Products/\(productsDirectoryName)"))
            try await copyDerivedDataArtifacts(
                into: macCatalystArtifactsDirectory,
                productsDirectory: productsDirectory,
                platform: .iOS,
                binaryArtifactDirectories: &binaryArtifactDirectories
            )
            await buildOutputReclaimer.reclaim(
                derivedDataPath: derivedDataPath,
                productsDirectoryName: productsDirectoryName,
                reservedProductsDirectoryNames: reservedProductsDirectoryNames
            )
        }

        /// Runs one of the warm's builds, giving it a result bundle that is removed as soon as it returns.
        ///
        /// `-resultBundlePath` is passed only so xcodebuild does not drop a bundle next to the project. The
        /// warm never reads them back, so without this every invocation leaves one behind in derived data for
        /// the rest of the command.
        private func build(
            _ xcodebuildTarget: XcodeBuildTarget,
            scheme: String,
            derivedDataPath: AbsolutePath,
            arguments: [XcodeBuildArgument],
            passthroughArguments: [String] = []
        ) async throws {
            let resultBundlePath = derivedDataPath.appending(component: UUID().uuidString)
            do {
                try await xcodeBuildController.build(
                    xcodebuildTarget,
                    scheme: scheme,
                    destination: nil,
                    rosetta: false,
                    derivedDataPath: derivedDataPath,
                    clean: false,
                    arguments: arguments,
                    passthroughXcodeBuildArguments: [
                        "-resultBundlePath",
                        resultBundlePath.pathString,
                    ] + passthroughArguments
                )
            } catch {
                await buildOutputReclaimer.reclaimResultBundle(at: resultBundlePath)
                throw error
            }
            await buildOutputReclaimer.reclaimResultBundle(at: resultBundlePath)
        }

        private func copyDerivedDataArtifacts(
            into: AbsolutePath,
            productsDirectory: AbsolutePath,
            platform: Platform,
            binaryArtifactDirectories: inout [Platform: Set<AbsolutePath>]
        ) async throws {
            for artifact in try await fileSystem.glob(directory: productsDirectory, include: ["*"]).collect() {
                try await fileSystem.copy(
                    artifact,
                    to: into.appending(component: artifact.basename)
                )
            }

            // Keep the build system's evaluated per-target maps before reclaiming its intermediates.
            // These staging files are not published; each slice records only observed DWARF source paths.
            let intermediates = productsDirectory.parentDirectory.parentDirectory.appending(component: "Intermediates.noindex")
            if try await fileSystem.exists(intermediates) {
                let prefixMaps = try await fileSystem.glob(
                    directory: intermediates,
                    include: ["*.build/\(productsDirectory.basename)/*.build/compilation-prefix-map.json"]
                ).collect()
                for prefixMap in prefixMaps {
                    let project = prefixMap.parentDirectory.parentDirectory.parentDirectory.basename
                    let target = prefixMap.parentDirectory.basename
                    let destination = into.appending(components: "tuist-prefix-maps", project, "\(target).json")
                    try await fileSystem.makeDirectory(at: destination.parentDirectory)
                    try await fileSystem.copy(prefixMap, to: destination)
                }
            }

            var platformDirectories = binaryArtifactDirectories[platform, default: Set()]
            platformDirectories.insert(into)
            binaryArtifactDirectories[platform] = platformDirectories
        }

        private func store(
            _ artifacts: [CacheGraphTargetBuiltArtifact],
            fingerprints: [String: [String: String]],
            architectures: [String: [String: [String]]],
            cacheStorage: CacheStoring,
            scratchDirectory: AbsolutePath,
            requiresSDKSlices: Bool
        ) async throws -> [CacheStorableTarget] {
            try await fileSystem.makeDirectory(at: scratchDirectory.appending(component: "Metadatas"))
            let storableTargets = Dictionary(
                uniqueKeysWithValues: try await artifacts
                    .reduce(into: [CacheStorableTarget: [AbsolutePath]]()) { acc, next in
                        acc[CacheStorableTarget(
                            target: next.graphTarget,
                            hash: next.hash,
                            metadata: .init(
                                binaryCacheFingerprints: fingerprints[next.hash] ?? [:],
                                requiresSDKSlices: requiresSDKSlices,
                                binaryCacheArchitectures: (architectures[next.hash] ?? [:])
                                    .filter { fingerprints[next.hash]?[$0.key] != nil }
                            )
                        )] = [next.path]
                    }.concurrentMap { storableTarget, paths in
                        let metadataFilePath = scratchDirectory.appending(
                            components: "Metadatas",
                            "\(storableTarget.name)-\(storableTarget.hash)",
                            "Metadata.plist"
                        )
                        let metadata = storableTarget.metadata
                        try await fileSystem.makeDirectory(at: metadataFilePath.parentDirectory)
                        try await fileSystem.writeAsPlist(metadata, at: metadataFilePath)
                        var paths = paths
                        paths.append(metadataFilePath)
                        return (storableTarget, paths)
                    }
            )

            return try await cacheStorage.store(storableTargets, cacheCategory: .binaries)
        }

        private func cacheableTargets(
            for graph: Graph,
            configuration: String?,
            config: Tuist,
            requestedTargetsToBinaryCache: Set<TargetQuery>,
            cacheProfile: CacheProfile,
            cacheStorage: CacheStoring,
            coverage: BinaryCacheCoverage,
            sdkSelection: BinaryCacheSDKSelection
        ) async throws -> CacheableTargets {
            let graphTraverser = GraphTraverser(graph: graph)

            // Apply the same profile-based filtering used by `tuist generate`.
            // Targets where shouldReplace returns false are excluded from cache warming.
            let decider = CacheProfileTargetReplacementDecider(profile: cacheProfile, exceptions: [])
            var excludedTargets = Set<String>()
            for graphTarget in graphTraverser.allTargets() {
                guard let project = graph.projects[graphTarget.path] else { continue }
                if !decider.shouldReplace(project: project, target: graphTarget.target) {
                    excludedTargets.insert(graphTarget.target.name)
                }
            }

            let hashesByCacheableTarget = try await cacheGraphContentHasher.contentHashes(
                for: graph,
                configuration: configuration,
                defaultConfiguration: config.project.generatedProject?.generationOptions.defaultConfiguration,
                excludedTargets: excludedTargets,
                destination: nil,
                coverage: coverage
            )

            // Binary replacement in the warm project runs under `.allPossible` whatever profile warms the
            // cache, so it asks for hashes this map does not hold as soon as the profile excludes anything,
            // and it has to hash the graph itself. Widening the hashing above to cover it is not an option:
            // hashing a target runs its `additionalHashingInputs` scripts, and excluding a target also makes
            // its dependents unhashable, which is what keeps a warm from storing artifacts the same profile
            // could never read back.
            let reusableHashes = excludedTargets.isEmpty ? hashesByCacheableTarget : [:]

            let selectedHashesByCacheableTarget: [GraphTarget: TargetContentHash]
            switch CacheWarmTargetGraphSelector.selection(
                graphTraverser: graphTraverser,
                requestedTargets: requestedTargetsToBinaryCache
            ) {
            case .allReachable:
                selectedHashesByCacheableTarget = hashesByCacheableTarget
            case let .explicit(allowedTargets):
                selectedHashesByCacheableTarget = Dictionary(
                    uniqueKeysWithValues: hashesByCacheableTarget.filter { allowedTargets.contains($0.key) }
                )
            case .noNonTestRoots:
                Logger.current.info("No non-test targets were selected for binary cache warming")
                return CacheableTargets(targetsToBuild: [], hashes: reusableHashes)
            }

            let sortedCacheableTargets = try graphTraverser.allTargetsTopologicalSorted()

            let cacheableTargets = sortedCacheableTargets.reduce(into: Set<CacheStorableTarget>()) { acc, next in
                if let targetContentHash = selectedHashesByCacheableTarget[next] {
                    acc.formUnion([CacheStorableTarget(target: next, hash: targetContentHash.hash)])
                }
            }

            let requestedItems = Set(selectedHashesByCacheableTarget.flatMap { target, hash -> [CacheStorableItem] in
                if let platformHashes = target.target.cachedBundlePlatformHashes(targetHash: hash.hash) {
                    return platformHashes.values.map { CacheStorableItem(name: target.target.name, hash: $0) }
                }
                return [CacheStorableItem(
                    name: target.target.name,
                    hash: hash.hash,
                    metadata: .init(
                        binaryCacheFingerprints: sdkSelection.fingerprints(hash.binaryCacheFingerprints),
                        requiresSDKSlices: sdkSelection != .all && !hash.binaryCacheFingerprints.isEmpty,
                        binaryCacheArchitectures: hash.binaryCacheArchitectures
                    )
                )]
            })
            // Only what to build is decided here, so remote hits are not downloaded.
            let cacheItems = try await cacheStorage.lookup(requestedItems, cacheCategory: .binaries, preserving: [])

            await RunMetadataStorage.current.update(
                binaryCacheItems: selectedHashesByCacheableTarget.reduce(into: [:]) { result, element in
                    var hit = cacheItems.keys.first(where: { $0.hash == element.value.hash })
                    if let platformHashes = element.key.target.cachedBundlePlatformHashes(targetHash: element.value.hash) {
                        let hits = cacheItems.keys.filter { Set(platformHashes.values).contains($0.hash) }
                        hit = hits.count == platformHashes.count ? hits.first.map {
                            CacheItem(name: $0.name, hash: element.value.hash, source: $0.source, cacheCategory: .binaries)
                        } : nil
                    }
                    let cacheItem = hit ?? CacheItem(
                        name: element.key.target.name,
                        hash: element.value.hash,
                        source: .miss,
                        cacheCategory: .binaries
                    )
                    result[element.key.path, default: [:]][element.key.target.name] = cacheItem
                }
            )

            await RunMetadataStorage.current.update(
                targetContentHashSubhashes: selectedHashesByCacheableTarget.reduce(into: [:]) { result, element in
                    result[element.value.hash] = element.value.subhashes
                }
            )

            let localPaths = Dictionary(
                cacheItems.compactMap { item, path in item.source == .local ? path.map { (item.hash, $0) } : nil },
                uniquingKeysWith: { first, _ in first }
            )
            let localHits = Dictionary(
                requestedItems.compactMap { item in localPaths[item.hash].map { (item, $0) } },
                uniquingKeysWith: { first, _ in first }
            )

            let existingTargetHashes = Set(
                cacheItems.map(\.key.hash)
            )

            return CacheableTargets(
                targetsToBuild: cacheableTargets.compactMap { cacheable in
                    let storedHashes = cacheable.target.target.cachedBundlePlatformHashes(targetHash: cacheable.hash)
                        .map { Array($0.values) } ?? [cacheable.hash]
                    return storedHashes.allSatisfy(existingTargetHashes.contains) ? nil : (cacheable.target, cacheable.hash)
                },
                hashes: reusableHashes,
                fingerprints: Dictionary(
                    selectedHashesByCacheableTarget.values.map { ($0.hash, $0.binaryCacheFingerprints) },
                    uniquingKeysWith: { first, _ in first }
                ),
                architectures: Dictionary(
                    selectedHashesByCacheableTarget.values.map { ($0.hash, $0.binaryCacheArchitectures) },
                    uniquingKeysWith: { first, _ in first }
                ),
                localHits: localHits
            )
        }
    }

    /// The outcome of hashing the graph before a warm: what has to be built, and the hashes every
    /// cacheable target resolved to.
    struct CacheableTargets {
        /// Targets whose artifact is missing from the cache, paired with the hash to store it under.
        let targetsToBuild: [(GraphTarget, String)]

        /// Content hash of every cacheable target in the graph, handed to the warm project's binary
        /// replacement so it does not hash the same graph a second time. Empty when a cache profile
        /// narrowed the hashing, since replacement would then need hashes this does not hold. Keyed by
        /// reference rather than by graph target, because the warm project is a different graph.
        let targetHashes: [TargetReference: TargetContentHash]

        let fingerprints: [String: [String: String]]

        /// Per hash, the architectures of each SDK whose consumers build fewer than the SDK's standard set.
        let architectures: [String: [String: [String]]]

        /// Targets the local cache served, with the path it returned for each.
        let localHits: [CacheStorableItem: AbsolutePath]

        init(
            targetsToBuild: [(GraphTarget, String)],
            hashes: [GraphTarget: TargetContentHash],
            fingerprints: [String: [String: String]] = [:],
            architectures: [String: [String: [String]]] = [:],
            localHits: [CacheStorableItem: AbsolutePath] = [:]
        ) {
            self.fingerprints = fingerprints
            self.architectures = architectures
            self.localHits = localHits
            self.targetsToBuild = targetsToBuild
            targetHashes = Dictionary(
                uniqueKeysWithValues: hashes.map {
                    (TargetReference(projectPath: $0.key.path, name: $0.key.target.name), $0.value)
                }
            )
        }
    }
#endif

#if canImport(TuistCacheEE)
    extension Target {
        fileprivate var isXCFrameworkCacheableProduct: Bool {
            [
                .framework,
                .staticFramework,
                .staticLibrary,
                .dynamicLibrary,
            ].contains(product)
        }
    }

    /// One platform's build of a target that `xcodebuild -create-xcframework` assembles into the cached XCFramework.
    private struct XCFrameworkSlice {
        let artifactPath: AbsolutePath
        let publicHeadersPath: AbsolutePath?
        let debugSymbolsPath: AbsolutePath?

        func createXCFrameworkArguments(product: Product) -> [String] {
            var arguments: [String]
            switch product {
            case .framework, .staticFramework:
                arguments = ["-framework", artifactPath.pathString]
            case .staticLibrary, .dynamicLibrary:
                arguments = ["-library", artifactPath.pathString]
                if let publicHeadersPath {
                    arguments.append(contentsOf: ["-headers", publicHeadersPath.pathString])
                }
            default:
                return []
            }
            if let debugSymbolsPath {
                arguments.append(contentsOf: ["-debug-symbols", debugSymbolsPath.pathString])
            }
            return arguments
        }
    }
#endif
