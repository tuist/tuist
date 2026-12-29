import FileSystem
import Foundation
import Path
import struct TSCUtility.Version
import TuistAlert
import TuistAutomation
import TuistCache
import TuistCI
import TuistConfig
import TuistConfigLoader
import TuistConstants
import TuistCore
import TuistEnvironment
import TuistExtension
import TuistGit
import TuistLoader
import TuistLogging
import TuistRootDirectoryLocator
import TuistServer
import TuistSnapshotsCommand
import TuistSupport
import TuistXCActivityLog
import TuistXcodeBuildProducts
import TuistXCResultService
import XcodeGraph
import XCResultParser

public enum TestServiceError: FatalError, Equatable {
    case schemeNotFound(scheme: String, existing: [String])
    case schemeWithoutTestableTargets(scheme: String, testPlan: String?)
    case testPlanNotFound(scheme: String, testPlan: String, existing: [String])
    case testIdentifierInvalid(value: String)
    case duplicatedTestTargets(Set<TestIdentifier>)
    case nothingToSkip(skipped: [TestIdentifier], included: [TestIdentifier])
    case actionInvalid
    case testProductsNotFound
    case unspecifiedPlatform(target: String, platforms: [String])
    case shardPlanningRequiresBuildOnly
    case shardIndexRequiresWithoutBuilding
    case shardingRequiresFullHandle
    case requestedTestsNotInProducts(requested: [String], built: [String])
    case cacheDestinationConflict(destination: CacheDestination, argument: String)
    case deviceCacheDestinationRequiresXcodebuildDestination

    // Error description

    public var description: String {
        switch self {
        case let .schemeNotFound(scheme, existing):
            return
                "Couldn't find scheme \(scheme). The available schemes are: \(existing.joined(separator: ", "))."
        case let .schemeWithoutTestableTargets(scheme, testPlan):
            let testPlanMessage: String
            if let testPlan, !testPlan.isEmpty {
                testPlanMessage = "test plan \(testPlan) in "
            } else {
                testPlanMessage = ""
            }
            return
                "The \(testPlanMessage)scheme \(scheme) cannot be built because it contains no buildable targets."
        case let .testPlanNotFound(scheme, testPlan, existing):
            let existingMessage: String
            if existing.isEmpty {
                existingMessage =
                    "We could not execute the test plan \(testPlan) because the scheme \(scheme) doesn't have test plans defined."
            } else {
                existingMessage =
                    "The test plan \(testPlan) in scheme \(scheme) doesn't exist. The following following test plans are defined: \(existing.joined(separator: ","))"
            }
            return "Couldn't find test plan \(testPlan) in scheme \(scheme). \(existingMessage)."
        case let .testIdentifierInvalid(value):
            return
                "Invalid test identifiers \(value). The expected format is TestTarget[/TestClass[/TestMethod]]."
        case let .duplicatedTestTargets(targets):
            return
                "The target identifier cannot be specified both in --test-targets and --skip-test-targets (were specified: \(targets.map(\.description).joined(separator: ", ")))"
        case let .nothingToSkip(skippedTargets, includedTargets):
            return
                "Some of the targets specified in --skip-test-targets (\(skippedTargets.map(\.description).joined(separator: ", "))) will always be skipped as they are not included in the targets specified (\(includedTargets.map(\.description).joined(separator: ", ")))"
        case .actionInvalid:
            return "Cannot specify both --build-only and --without-building"
        case .testProductsNotFound:
            return "Could not find .xctestproducts bundle. Pass -derivedDataPath explicitly."
        case let .unspecifiedPlatform(target, platforms):
            return
                "Could not infer which platform to use for the multi-platform target \(target) (\(platforms.joined(separator: ", "))). Pass --platform or forward a destination to xcodebuild after --."
        case .shardPlanningRequiresBuildOnly:
            return
                "Shard planning flags (--shard-min/--shard-max/--shard-total) only apply when building tests for sharding. Pass --build-only to create a shard plan, or remove the shard flag(s) to run tests normally."
        case .shardIndexRequiresWithoutBuilding:
            return
                "--shard-index only applies when executing a previously built shard. Pass --without-building to run the shard, or remove --shard-index to run tests normally."
        case .shardingRequiresFullHandle:
            return
                "Test sharding requires a Tuist account. The 'Tuist.swift' file is missing a fullHandle. See how to set up a Tuist project at: https://tuist.dev/en/docs/guides/server/accounts-and-projects#projects"
        case let .requestedTestsNotInProducts(requested, built):
            return
                "None of the requested test identifiers (\(requested.joined(separator: ", "))) can run against these test products, which were built for \(built.joined(separator: ", "))."
        case let .cacheDestinationConflict(destination, argument):
            return
                "--destination \(destination.rawValue) restricts the project to \(destination.rawValue) and native macOS destinations, so it can't test with \(argument). Pass a matching --destination, or --destination all."
        case .deviceCacheDestinationRequiresXcodebuildDestination:
            return
                "--destination device requires a device destination after the terminator, for example: tuist test --destination device -- -destination 'platform=iOS,id=<device-udid>'. Without one, Tuist tests on a simulator."
        }
    }

    // Error type

    public var type: ErrorType {
        switch self {
        case .schemeNotFound, .schemeWithoutTestableTargets, .testPlanNotFound,
             .testIdentifierInvalid, .duplicatedTestTargets, .requestedTestsNotInProducts,
             .nothingToSkip, .actionInvalid, .testProductsNotFound, .unspecifiedPlatform,
             .shardPlanningRequiresBuildOnly, .shardIndexRequiresWithoutBuilding,
             .shardingRequiresFullHandle, .cacheDestinationConflict,
             .deviceCacheDestinationRequiresXcodebuildDestination:
            return .abort
        }
    }
}

public struct TestService { // swiftlint:disable:this type_body_length
    private let generatorFactory: GeneratorFactorying
    private let cacheStorageFactory: CacheStorageFactorying
    private let xcodebuildController: XcodeBuildControlling
    private let buildGraphInspector: BuildGraphInspecting
    private let simulatorController: SimulatorControlling
    private let cacheDirectoriesProvider: CacheDirectoriesProviding
    private let configLoader: ConfigLoading
    private let fileSystem: FileSysteming
    private let xcResultService: XCResultServicing
    private let xcResultToolController: XCResultToolControlling
    private let xcodeBuildAgumentParser: XcodeBuildArgumentParsing
    private let gitController: GitControlling
    private let rootDirectoryLocator: RootDirectoryLocating
    private let uploadResultBundleService: UploadResultBundleServicing
    private let derivedDataLocator: DerivedDataLocating
    private let testExecutionModeResolver: TestExecutionModeResolving
    private let testCoverageEvidenceService: TestCoverageEvidenceServicing
    private let coverageExportService: CoverageExportServicing
    private let createTestService: CreateTestServicing
    private let gitHistoryService: GitHistoryServicing
    private let machineEnvironment: MachineEnvironmentRetrieving
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let ciController: CIControlling
    private let clock: Clock
    private let testQuarantineService: TestQuarantineServicing
    private let testCaseListService: TestCaseListServicing
    private let shardPlanService: ShardPlanServicing
    private let shardMatrixOutputService: ShardMatrixOutputServicing
    private let shardService: ShardServicing
    private let xcActivityLogController: XCActivityLogControlling
    private let uploadBuildRunService: UploadBuildRunServicing?
    private let stressNewTestsService: StressNewTestsServicing
    private let coverageBuildSourcesService: CoverageBuildSourcesService
    private let resolveTestImpactBaselineService: ResolveTestImpactBaselineServicing
    private let createTestImpactRunService: CreateTestImpactRunServicing

    public init(
        generatorFactory: GeneratorFactorying,
        cacheStorageFactory: CacheStorageFactorying
    ) {
        let manifestLoader = ManifestLoader.current
        let configLoader = ConfigLoader()
        self.init(
            generatorFactory: generatorFactory,
            cacheStorageFactory: cacheStorageFactory,
            configLoader: configLoader
        )
    }

    init(
        generatorFactory: GeneratorFactorying = GeneratorFactory(),
        cacheStorageFactory: CacheStorageFactorying = EmptyCacheStorageFactory(),
        xcodebuildController: XcodeBuildControlling = XcodeBuildController(),
        buildGraphInspector: BuildGraphInspecting = BuildGraphInspector(),
        simulatorController: SimulatorControlling = SimulatorController(),
        cacheDirectoriesProvider: CacheDirectoriesProviding = CacheDirectoriesProvider(),
        configLoader: ConfigLoading,
        fileSystem: FileSysteming = FileSystem(),
        xcResultService: XCResultServicing = XCResultService(),
        xcResultToolController: XCResultToolControlling = XCResultToolController(),
        xcodeBuildArgumentParser: XcodeBuildArgumentParsing = XcodeBuildArgumentParser(),
        gitController: GitControlling = GitController(),
        rootDirectoryLocator: RootDirectoryLocating = RootDirectoryLocator(),
        uploadResultBundleService: UploadResultBundleServicing = UploadResultBundleService(),
        derivedDataLocator: DerivedDataLocating = DerivedDataLocator(),
        testExecutionModeResolver: TestExecutionModeResolving = TestExecutionModeResolver(),
        testCoverageEvidenceService: TestCoverageEvidenceServicing = TestCoverageEvidenceService(),
        coverageExportService: CoverageExportServicing = CoverageExportService(),
        createTestService: CreateTestServicing = CreateTestService(),
        gitHistoryService: GitHistoryServicing = GitHistoryService(),
        machineEnvironment: MachineEnvironmentRetrieving = MachineEnvironment.shared,
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        ciController: CIControlling = CIController(),
        clock: Clock = WallClock(),
        testQuarantineService: TestQuarantineServicing = TestQuarantineService(),
        testCaseListService: TestCaseListServicing = TestCaseListService(),
        shardPlanService: ShardPlanServicing = ShardPlanService(),
        shardMatrixOutputService: ShardMatrixOutputServicing = ShardMatrixOutputService(),
        shardService: ShardServicing = ShardService(),
        xcActivityLogController: XCActivityLogControlling = XCActivityLogController(),
        uploadBuildRunService: UploadBuildRunServicing? = UploadBuildRunService(),
        stressNewTestsService: StressNewTestsServicing = StressNewTestsService(),
        coverageBuildSourcesService: CoverageBuildSourcesService = CoverageBuildSourcesService(),
        resolveTestImpactBaselineService: ResolveTestImpactBaselineServicing = ResolveTestImpactBaselineService(),
        createTestImpactRunService: CreateTestImpactRunServicing = CreateTestImpactRunService()
    ) {
        self.coverageBuildSourcesService = coverageBuildSourcesService
        self.resolveTestImpactBaselineService = resolveTestImpactBaselineService
        self.createTestImpactRunService = createTestImpactRunService
        self.generatorFactory = generatorFactory
        self.cacheStorageFactory = cacheStorageFactory
        self.xcodebuildController = xcodebuildController
        self.buildGraphInspector = buildGraphInspector
        self.simulatorController = simulatorController
        self.cacheDirectoriesProvider = cacheDirectoriesProvider
        self.configLoader = configLoader
        self.fileSystem = fileSystem
        self.xcResultService = xcResultService
        self.xcResultToolController = xcResultToolController
        xcodeBuildAgumentParser = xcodeBuildArgumentParser
        self.gitController = gitController
        self.rootDirectoryLocator = rootDirectoryLocator
        self.uploadResultBundleService = uploadResultBundleService
        self.derivedDataLocator = derivedDataLocator
        self.testExecutionModeResolver = testExecutionModeResolver
        self.testCoverageEvidenceService = testCoverageEvidenceService
        self.coverageExportService = coverageExportService
        self.createTestService = createTestService
        self.gitHistoryService = gitHistoryService
        self.machineEnvironment = machineEnvironment
        self.serverEnvironmentService = serverEnvironmentService
        self.ciController = ciController
        self.clock = clock
        self.testQuarantineService = testQuarantineService
        self.testCaseListService = testCaseListService
        self.shardPlanService = shardPlanService
        self.shardMatrixOutputService = shardMatrixOutputService
        self.shardService = shardService
        self.xcActivityLogController = xcActivityLogController
        self.uploadBuildRunService = uploadBuildRunService
        self.stressNewTestsService = stressNewTestsService
    }

    public static func validateParameters(
        testTargets: [TestIdentifier],
        skipTestTargets: [TestIdentifier]
    ) throws {
        let targetsIntersection = Set(testTargets)
            .intersection(skipTestTargets)
        if !targetsIntersection.isEmpty {
            throw TestServiceError.duplicatedTestTargets(targetsIntersection)
        }
    }

    static func validate(
        cacheDestination: CacheDestination,
        deviceName: String?,
        passthroughXcodeBuildArguments: [String]
    ) throws {
        guard cacheDestination != .all else { return }
        if cacheDestination == .device, let deviceName {
            throw TestServiceError.cacheDestinationConflict(destination: cacheDestination, argument: "--device \(deviceName)")
        }
        let xcodebuildDestinations = passthroughXcodeBuildArguments.indices.compactMap { index -> String? in
            guard passthroughXcodeBuildArguments[index] == "-destination",
                  passthroughXcodeBuildArguments.indices.contains(index + 1)
            else { return nil }
            return passthroughXcodeBuildArguments[index + 1]
        }
        if cacheDestination == .device, xcodebuildDestinations.isEmpty {
            throw TestServiceError.deviceCacheDestinationRequiresXcodebuildDestination
        }
        for xcodebuildDestination in xcodebuildDestinations {
            var parameters: [String: String] = [:]
            for component in xcodebuildDestination.split(separator: ",") {
                let pair = component.split(separator: "=", maxSplits: 1)
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                guard pair.count == 2 else { continue }
                parameters[pair[0].replacingOccurrences(of: "generic/", with: "")] = pair[1]
            }
            guard let platform = parameters["platform"] else { continue }
            let isCompatible = if platform == "macos" {
                parameters["variant"].map { $0 == "macos" } ?? true
            } else {
                platform.hasSuffix("simulator") == (cacheDestination == .simulator)
            }
            if !isCompatible {
                throw TestServiceError.cacheDestinationConflict(
                    destination: cacheDestination,
                    argument: "-destination '\(xcodebuildDestination)'"
                )
            }
        }
    }

    // swiftlint:disable:next function_body_length
    public func run(
        runId: String,
        schemeName: String?,
        clean: Bool,
        noUpload: Bool,
        configuration: String?,
        path: AbsolutePath,
        deviceName: String?,
        platform: String?,
        osVersion: String?,
        action: XcodeBuildTestAction,
        rosetta: Bool,
        skipUITests: Bool,
        skipUnitTests: Bool,
        resultBundlePath: AbsolutePath?,
        derivedDataPath: String?,
        retryCount: Int,
        testTargets: [TestIdentifier],
        skipTestTargets: [TestIdentifier],
        testPlanConfiguration: TestPlanConfiguration?,
        validateTestTargetsParameters: Bool = true,
        ignoreBinaryCache: Bool,
        ignoreSelectiveTesting: Bool,
        generateOnly: Bool,
        passthroughXcodeBuildArguments: [String],
        skipQuarantine: Bool = false,
        shardReference: String? = nil,
        shardPlanId: String? = nil,
        shardGranularity: ShardGranularity = .module,
        shardMin: Int? = nil,
        shardMax: Int? = nil,
        shardTotal: Int? = nil,
        shardMaxDuration: Int? = nil,
        shardIndex: Int? = nil,
        shardSkipUpload: Bool = false,
        shardArchivePath: AbsolutePath? = nil,
        mode: TestProcessingMode? = nil,
        stressNewTests: StressNewTestsMode? = nil,
        cacheDestination: CacheDestination = .all
    ) async throws {
        try Self.validate(
            cacheDestination: cacheDestination,
            deviceName: deviceName,
            passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
        )
        if validateTestTargetsParameters {
            try Self.validateParameters(
                testTargets: testTargets,
                skipTestTargets: skipTestTargets
            )
        }

        let isSharding = shardMin != nil || shardMax != nil || shardTotal != nil
        if isSharding, action != .build {
            throw TestServiceError.shardPlanningRequiresBuildOnly
        }
        if shardIndex != nil, action != .testWithoutBuilding {
            throw TestServiceError.shardIndexRequiresWithoutBuilding
        }

        // Load config
        let config = try await configLoader.loadConfig(path: path)
            .assertingIsGeneratedProjectOrSwiftPackage(
                errorMessageOverride:
                "The 'tuist test' command is for generated projects or Swift packages. Please use 'tuist xcodebuild test' instead."
            )

        let mode = mode ?? TestProcessingMode.default(for: config.url)

        let (mutedQuarantinedTests, skippedQuarantinedTests) = try await fetchQuarantinedTests(
            skipQuarantine: skipQuarantine,
            config: config
        )
        var skipTestTargets = skipTestTargets + skippedQuarantinedTests
        await RunMetadataStorage.current.update(
            skippedQuarantinedTestIdentifiers: Set(skippedQuarantinedTests.map(\.description))
        )

        if let shardIndex, action == .testWithoutBuilding {
            try await runShard(
                shardIndex: shardIndex,
                noUpload: noUpload,
                schemeName: schemeName,
                path: path,
                config: config,
                deviceName: deviceName,
                platform: platform,
                osVersion: osVersion,
                rosetta: rosetta,
                resultBundlePath: resultBundlePath,
                derivedDataPath: derivedDataPath,
                retryCount: retryCount,
                testTargets: testTargets,
                skipTestTargets: skipTestTargets,
                testPlanConfiguration: testPlanConfiguration,
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
                runId: runId,
                shardReference: shardReference,
                shardPlanId: shardPlanId,
                shardArchivePath: shardArchivePath,
                quarantinedTests: mutedQuarantinedTests,
                mode: mode,
                stressNewTests: stressNewTests
            )
            return
        }

        if action == .testWithoutBuilding,
           let testProductsPath = try await selectiveTestingBundlePath(
               passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
               relativeTo: path
           )
        {
            try await runTestWithoutBuildingFromBundle(
                schemeName: schemeName,
                testProductsPath: testProductsPath,
                noUpload: noUpload,
                config: config,
                deviceName: deviceName,
                platform: platform,
                osVersion: osVersion,
                rosetta: rosetta,
                resultBundlePath: resultBundlePath,
                derivedDataPath: derivedDataPath,
                testTargets: testTargets,
                skipTestTargets: skipTestTargets,
                testPlanConfiguration: testPlanConfiguration,
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
                runId: runId,
                quarantinedTests: mutedQuarantinedTests,
                mode: mode,
                stressNewTests: stressNewTests
            )
            return
        }

        let cacheStorage = try await cacheStorageFactory.cacheStorageFallingBackToLocal(config: config)

        let destination = try await destination(
            arguments: passthroughXcodeBuildArguments,
            deviceName: deviceName,
            osVersion: osVersion
        )

        let testImpactSelector = try testImpactSelector(
            config: config,
            path: path,
            action: action,
            ignoreSelectiveTesting: ignoreSelectiveTesting,
            schemeName: schemeName,
            testPlan: testPlanConfiguration?.testPlan,
            platform: platform,
            passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
            destinationSimulator: destination
        )

        let testGenerator = generatorFactory.testing(
            config: config,
            testPlan: testPlanConfiguration?.testPlan,
            includedTargets: Set(testTargets.map(\.target)),
            excludedTargets: Set(skipTestTargets.filter { $0.class == nil && $0.method == nil }.map(\.target)),
            skipUITests: skipUITests,
            skipUnitTests: skipUnitTests,
            configuration: configuration,
            ignoreBinaryCache: ignoreBinaryCache,
            ignoreSelectiveTesting: ignoreSelectiveTesting,
            cacheStorage: cacheStorage,
            destination: destination,
            schemeName: schemeName,
            coverage: .resolved(config: config),
            sdkSelection: cacheDestination.sdkSelection
        )

        Logger.current.info("Generating project for testing", metadata: .section)
        let (_, graph, mapperEnvironment) = try await TestImpactSelector.$current.withValue(testImpactSelector) {
            try await testGenerator.generateWithGraph(
                path: path,
                options: config.project.generatedProject?.generationOptions
            )
        }
        let testImpactOutcome = await testImpactSelector?.outcome
        await RunMetadataStorage.current.update(testImpactRunId: testImpactOutcome?.runID)
        await RunMetadataStorage.current.update(testImpactCoverageScope: testImpactOutcome?.coverageScope)
        Self.logAnsweredCoverageScope(testImpactOutcome?.coverageScope, config: config)
        var testImpactSkipList = testImpactOutcome?.skipList
        if !isSharding {
            await RunMetadataStorage.current.update(testImpactSkip: testImpactSkipList?.identifiers)
        }

        // Which cached binaries carry coverage counters, for the server to judge the run's coverage
        // per target; read off the binaries once they are in place.
        if UploadResultBundleService.uploadsCoverage(config: config) {
            let binaryCacheItems = await RunMetadataStorage.current.binaryCacheItems
            if !binaryCacheItems.isEmpty {
                let graphWithSources = mapperEnvironment.initialGraphWithSources ?? mapperEnvironment.initialGraph ?? graph
                let annotatedItems = CoverageInstrumentation.annotate(
                    binaryCacheItems,
                    graph: graphWithSources,
                    generatedGraph: graph
                )
                await RunMetadataStorage.current.update(binaryCacheItems: annotatedItems)
                warnAboutPlainRepositoryBinaries(
                    annotatedItems,
                    graph: graphWithSources,
                    collectsCoverage: Self.coverageEnabled(
                        testAction: Self.testedScheme(named: schemeName, in: graph)?.testAction,
                        xcodebuildArguments: passthroughXcodeBuildArguments,
                        config: config
                    ) == true
                )
            }
        }

        if generateOnly {
            return
        }

        let targetTags = testTargetTags(in: mapperEnvironment.initialGraph ?? graph)
        let testTargets = try resolveTestTargets(testTargets, targetTags: targetTags)
        skipTestTargets = try skipTestTargets.flatMap { try $0.resolvingTargetQuery(targetTags: targetTags) }

        let graphTraverser = GraphTraverser(graph: graph)
        let version = osVersion?.version()
        let testableSchemes =
            buildGraphInspector.testableSchemes(graphTraverser: graphTraverser)
                + buildGraphInspector.workspaceSchemes(graphTraverser: graphTraverser)
        Logger.current.log(
            level: .debug,
            "Found the following testable schemes: \(Set(testableSchemes.map(\.name)).joined(separator: ", "))"
        )

        let currentPath = try await Environment.current.pathRelativeToWorkingDirectory(nil)
        let derivedDataPath = try derivedDataPath.map {
            try AbsolutePath(
                validating: $0,
                relativeTo: currentPath
            )
        }

        // Without a bundle, the build-only run left its selection next to the `.xctestrun` it wrote.
        if action == .testWithoutBuilding,
           let buildProductsPath = try await buildProductsWithRunMetadata(
               derivedDataPath: derivedDataPath,
               passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
           )
        {
            await RunMetadataStorage.current.restoreMetadata(from: buildProductsPath)
            testImpactSkipList = await RunMetadataStorage.current.testImpactSkip.map { TestImpactSkipList(identifiers: $0) }
        }

        let passedResultBundlePath = resultBundlePath

        let runResultBundlePath =
            try cacheDirectoriesProvider
                .cacheDirectory(for: .runs)
                .appending(components: runId, "\(Constants.resultBundleName).xcresult")

        let resultBundlePath = try await self.resultBundlePath(
            runResultBundlePath: runResultBundlePath,
            passedResultBundlePath: passedResultBundlePath,
            config: config
        )

        let schemes: [Scheme]
        if let schemeName {
            guard let scheme = graphTraverser.schemes().first(where: { $0.name == schemeName })
            else {
                let schemes =
                    mapperEnvironment.initialGraph.map(GraphTraverser.init)?.schemes()
                        ?? graphTraverser.schemes()
                if let scheme = schemes.first(where: { $0.name == schemeName }) {
                    Self.logTestImpactOutcome(
                        testImpactOutcome, recordsEvidence: TestCoverageEvidenceService.records(
                            config: TestCoverageEvidenceService.config(
                                config, answeredScope: testImpactOutcome?.coverageScope
                            )
                        )
                    )
                    Logger.current.log(
                        level: .info,
                        "The scheme \(schemeName)'s test action has no tests to run, finishing early."
                    )
                    await updateTestServiceAnalytics(
                        mapperEnvironment: mapperEnvironment,
                        schemes: [scheme],
                        testPlanConfiguration: testPlanConfiguration,
                        action: action,
                        testTargets: testTargets,
                        skipTestTargets: skipTestTargets,
                        passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
                    )
                    try await finishSkippedTests(
                        schemes: [scheme],
                        mapperEnvironment: mapperEnvironment,
                        testPlanConfiguration: testPlanConfiguration,
                        config: config,
                        action: action,
                        isSharding: isSharding,
                        xcodebuildArguments: passthroughXcodeBuildArguments
                    )
                    return
                } else {
                    throw TestServiceError.schemeNotFound(
                        scheme: schemeName,
                        existing: Set(schemes.map(\.name)).map { $0 }
                    )
                }
            }

            await updateTestServiceAnalytics(
                mapperEnvironment: mapperEnvironment,
                schemes: [scheme],
                testPlanConfiguration: testPlanConfiguration,
                action: action,
                testTargets: testTargets,
                skipTestTargets: skipTestTargets,
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
            )

            switch (
                testPlanConfiguration?.testPlan,
                scheme.testAction?.targets.isEmpty,
                scheme.testAction?.testPlans?.isEmpty
            ) {
            case (_, false, _), (_, _, false):
                break
            case (nil, true, _), (nil, nil, _):
                Logger.current.log(
                    level: .info,
                    "The scheme \(schemeName)'s test action has no tests to run, finishing early."
                )
                try await finishSkippedTests(
                    schemes: [scheme],
                    mapperEnvironment: mapperEnvironment,
                    testPlanConfiguration: testPlanConfiguration,
                    config: config,
                    action: action,
                    isSharding: isSharding,
                    xcodebuildArguments: passthroughXcodeBuildArguments
                )
                return
            case (_?, _, true), (_?, _, nil):
                Logger.current.log(
                    level: .info,
                    "The scheme \(schemeName)'s test action has no test plans to run, finishing early."
                )
                try await finishSkippedTests(
                    schemes: [scheme],
                    mapperEnvironment: mapperEnvironment,
                    testPlanConfiguration: testPlanConfiguration,
                    config: config,
                    action: action,
                    isSharding: isSharding,
                    xcodebuildArguments: passthroughXcodeBuildArguments
                )
                return
            default:
                break
            }

            schemes = [scheme]
        } else {
            schemes = buildGraphInspector.workspaceSchemes(graphTraverser: graphTraverser)
            await updateTestServiceAnalytics(
                mapperEnvironment: mapperEnvironment,
                schemes: mapperEnvironment.initialGraph.map {
                    buildGraphInspector.workspaceSchemes(graphTraverser: GraphTraverser(graph: $0))
                } ?? schemes,
                testPlanConfiguration: testPlanConfiguration,
                action: action,
                testTargets: testTargets,
                skipTestTargets: skipTestTargets,
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
            )
        }

        // The schemes' targets and files, for the coverage export to attribute what it measures;
        // from the graph before the binary cache replaced any target with its xcframework, and
        // before the targets' sources were stripped (`initialGraph` keeps no sources).
        await coverageBuildSourcesService.record(
            config: config,
            targets: CoverageBuildTargets.targets(
                schemes: schemes,
                graph: mapperEnvironment.initialGraphWithSources ?? mapperEnvironment.initialGraph ?? graph,
                generatedGraph: graph
            )
        )

        if !shouldRunTest(
            for: schemes,
            testPlanConfiguration: testPlanConfiguration,
            mapperEnvironment: mapperEnvironment,
            graph: graph,
            action: action,
            requestedTestTargets: testTargets,
            passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
            testImpactOutcome: testImpactOutcome,
            recordsEvidence: TestCoverageEvidenceService.records(
                config: TestCoverageEvidenceService.config(
                    config, answeredScope: testImpactOutcome?.coverageScope
                )
            )
        ) {
            try await finishSkippedTests(
                schemes: schemes,
                mapperEnvironment: mapperEnvironment,
                testPlanConfiguration: testPlanConfiguration,
                config: config,
                action: action,
                isSharding: isSharding,
                xcodebuildArguments: passthroughXcodeBuildArguments
            )
            return
        }

        var passthroughXcodeBuildArguments = passthroughXcodeBuildArguments

        if isSharding, action == .build,
           !passthroughXcodeBuildArguments.contains("-testProductsPath")
        {
            let testProductsDir = try await fileSystem.makeTemporaryDirectory(prefix: "shard-test-products")
            let productsPath = testProductsDir.appending(component: "TestProducts.xctestproducts")
            passthroughXcodeBuildArguments += ["-testProductsPath", productsPath.pathString]
        }

        // Unsharded runs skip single tests in the test process. Modules with nothing selected were
        // pruned from the project; sharded runs read their lists from the shard.
        var testImpactEnvironment: [String: String] = [:]
        if !isSharding, let testImpactSkipList {
            testImpactEnvironment = try await testImpactSkipList.environment(
                directory: fileSystem.makeTemporaryDirectory(prefix: "test-impact"),
                fileSystem: fileSystem
            )
        }

        do {
            let didRunTests = try await XcodeBuildEnvironment.$additionalVariables.withValue(
                XcodeBuildEnvironment.additionalVariables.merging(testImpactEnvironment) { _, new in new }
            ) { try await testSchemes(
                schemes,
                graph: graph,
                mapperEnvironment: mapperEnvironment,
                cacheStorage: cacheStorage,
                clean: clean,
                noUpload: noUpload,
                configuration: configuration,
                version: version,
                deviceName: deviceName,
                platform: platform,
                action: action,
                rosetta: rosetta,
                resultBundlePath: resultBundlePath,
                passedResultBundlePath: passedResultBundlePath,
                derivedDataPath: derivedDataPath,
                retryCount: retryCount,
                testTargets: testTargets,
                skipTestTargets: skipTestTargets,
                testPlanConfiguration: testPlanConfiguration,
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
                config: config,
                quarantinedTests: mutedQuarantinedTests,
                mode: mode,
                stressNewTests: stressNewTests,
                destinationSimulator: destination
            ) }
            if !didRunTests {
                try await finishSkippedTests(
                    schemes: schemes,
                    mapperEnvironment: mapperEnvironment,
                    testPlanConfiguration: testPlanConfiguration,
                    config: config,
                    action: action,
                    isSharding: isSharding,
                    xcodebuildArguments: passthroughXcodeBuildArguments
                )
                return
            }
        } catch {
            try await copyResultBundlePathIfNeeded(
                runResultBundlePath: runResultBundlePath,
                resultBundlePath: resultBundlePath
            )
            throw error
        }

        try await copyResultBundlePathIfNeeded(
            runResultBundlePath: runResultBundlePath,
            resultBundlePath: resultBundlePath
        )

        if action == .build {
            let selectiveTestingGraph = computeSelectiveTestingGraph(
                mapperEnvironment: mapperEnvironment,
                graph: graph,
                schemes: schemes,
                testPlanConfiguration: testPlanConfiguration,
                requestedTestIdentifiers: testTargets
            )

            var writtenGraphDirectories: Set<AbsolutePath> = []

            if let testProductsPath = try? await resolveTestProductsPath(
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
                derivedDataPath: derivedDataPath,
                relativeTo: path
            ) {
                try await fileSystem.writeAsJSON(
                    selectiveTestingGraph,
                    at: testProductsPath.appending(component: SelectiveTestingGraph.fileName)
                )
                writtenGraphDirectories.insert(testProductsPath)

                await RunMetadataStorage.current.writeMetadata(to: testProductsPath)
                await coverageBuildSourcesService.write(
                    to: testProductsPath,
                    derivedDataDirectory: await projectDerivedDataDirectory(
                        derivedDataPath: derivedDataPath,
                        passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
                        workspacePath: graphTraverser.workspace.xcWorkspacePath
                    ),
                    config: config
                )

                if isSharding,
                   let fullHandle = config.fullHandle
                {
                    let serverURL = try serverEnvironmentService.url(configServerURL: config.url)
                    let buildRunId = await RunMetadataStorage.current.buildRunId
                    _ = try await shardPlanService.plan(
                        xctestproductsPath: testProductsPath,
                        projectPath: path,
                        reference: shardReference,
                        shardGranularity: shardGranularity,
                        shardMin: shardMin,
                        shardMax: shardMax,
                        shardTotal: shardTotal,
                        shardMaxDuration: shardMaxDuration,
                        fullHandle: fullHandle,
                        serverURL: serverURL,
                        buildRunId: buildRunId,
                        requestedTestIdentifiers: testTargets,
                        skipUpload: shardSkipUpload,
                        archivePath: shardArchivePath,
                        testImpactRunId: testImpactOutcome?.runID
                    )
                }
            }

            // Also persist the graph next to any `.xctestrun` files in derived data. CI pipelines
            // that cache raw xctestrun output (rather than an `.xctestproducts` bundle) can then
            // hand it to a later `tuist test --without-building -- -xctestrun <path>` invocation,
            // which reuses the graph and skips project generation entirely.
            // The run metadata goes there too, so a later `--without-building` run that only shares the
            // derived data reports the coverage-based selection this build made.
            for xctestrunDirectory in try await xctestrunOutputDirectories(
                derivedDataPath: try await buildDerivedDataPath(
                    derivedDataPath,
                    passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
                )
            )
                where !writtenGraphDirectories.contains(xctestrunDirectory)
            {
                try await fileSystem.writeAsJSON(
                    selectiveTestingGraph,
                    at: xctestrunDirectory.appending(component: SelectiveTestingGraph.fileName)
                )
                await RunMetadataStorage.current.writeMetadata(to: xctestrunDirectory)
                writtenGraphDirectories.insert(xctestrunDirectory)
            }
        }
    }

    /// xcodebuild emits `.xctestrun` files at the top of `<derivedData>/Build/Products/` — the
    /// `.xctest`, `.framework`, and `.dSYM` bundles that share that directory can contain thousands
    /// of nested files, so a recursive glob is wasteful. Stick to the shallow location that Xcode
    /// actually writes to.
    private func xctestrunOutputDirectories(derivedDataPath: AbsolutePath?) async throws -> [AbsolutePath] {
        guard let derivedDataPath else { return [] }
        let buildProductsPath = derivedDataPath.appending(components: "Build", "Products")
        guard try await fileSystem.exists(buildProductsPath) else { return [] }
        let hasXctestrun = try await !fileSystem
            .glob(directory: buildProductsPath, include: ["*.xctestrun"])
            .collect()
            .isEmpty
        return hasXctestrun ? [buildProductsPath] : []
    }

    /// The derived data a build writes into: `--derived-data-path`, else `-derivedDataPath` after `--`.
    private func buildDerivedDataPath(
        _ derivedDataPath: AbsolutePath?,
        passthroughXcodeBuildArguments: [String]
    ) async throws -> AbsolutePath? {
        if let derivedDataPath { return derivedDataPath }
        guard let passed = passedValue(for: "-derivedDataPath", arguments: passthroughXcodeBuildArguments) else { return nil }
        return try AbsolutePath(validating: passed, relativeTo: try await Environment.current.currentWorkingDirectory())
    }

    /// The `Build/Products` directory holding the run metadata a build-only run wrote next to its
    /// `.xctestrun` files, nil when there is none or when an `.xctestrun` there is newer than it:
    /// another build, made without Tuist, replaced the products since.
    private func buildProductsWithRunMetadata(
        derivedDataPath: AbsolutePath?,
        passthroughXcodeBuildArguments: [String]
    ) async throws -> AbsolutePath? {
        guard let buildProductsPath = try await xctestrunOutputDirectories(
            derivedDataPath: try await buildDerivedDataPath(
                derivedDataPath,
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
            )
        ).first,
            let metadata = try? await fileSystem.fileMetadata(at: buildProductsPath.appending(component: RunMetadata.fileName))
        else { return nil }
        let xctestruns = try await fileSystem.glob(directory: buildProductsPath, include: ["*.xctestrun"]).collect()
        for xctestrun in xctestruns {
            if let xctestrunMetadata = try? await fileSystem.fileMetadata(at: xctestrun),
               xctestrunMetadata.lastModificationDate > metadata.lastModificationDate
            {
                return nil
            }
        }
        return buildProductsPath
    }

    // MARK: - Coverage-based test selection

    /// The selector that applies coverage-based test selection while the project is generated, nil
    /// when the run doesn't select: selective testing is off, the run is local and local selection isn't on
    /// (`selectsHere`), the project has no Tuist account, or the run only executes tests built earlier,
    /// which read the selection from the build. A run that uploads no coverage still selects, from the
    /// evidence other runs recorded. A run its caller narrowed selects among the tests it names.
    private func testImpactSelector(
        config: Tuist,
        path: AbsolutePath,
        action: XcodeBuildTestAction,
        ignoreSelectiveTesting: Bool,
        schemeName: String?,
        testPlan: String?,
        platform: String?,
        passthroughXcodeBuildArguments: [String],
        destinationSimulator: SimulatorDeviceAndRuntime?
    ) throws -> TestImpactSelector? {
        guard Self.selectsTestsByCoverage(config: config),
              Self.selectsHere(config: config, isCI: Environment.current.isCI, environment: Environment.current.variables),
              !ignoreSelectiveTesting,
              action != .testWithoutBuilding,
              let fullHandle = config.fullHandle
        else { return nil }
        let destination = passedValue(for: "-destination", arguments: passthroughXcodeBuildArguments)
        let resolvedDestination = destination.map { platformDestination($0, simulator: destinationSimulator) }
        return TestImpactSelector(
            invocation: TestImpactSelector.Invocation(
                fullHandle: fullHandle,
                serverURL: try serverEnvironmentService.url(configServerURL: config.url),
                path: path,
                scheme: schemeName,
                testPlan: testPlan,
                destination: destination,
                platform: platform.flatMap { try? XcodeGraph.Platform.from(commandLineValue: $0) }
                    ?? resolvedDestination.flatMap(XcodeGraph.Platform.init(xcodebuildDestination:)),
                coverage: UploadResultBundleService.uploadsCoverage(config: config),
                trackedFiles: config.testInsights.selectiveTesting?.trackedFiles ?? [],
                coveragePaths: config.testInsights.coverage.paths
            ),
            gitController: gitController,
            resolveBaselineService: resolveTestImpactBaselineService,
            createRunService: createTestImpactRunService,
            gitHistoryService: gitHistoryService
        )
    }

    /// Whether the project selects tests by coverage: `Tuist.swift`'s `.selectiveTesting(strategy: .coverage())`.
    static func selectsTestsByCoverage(config: Tuist) -> Bool {
        config.testInsights.selectiveTesting?.strategy == .coverage
    }

    /// Whether coverage selects where the run runs: always on CI, and locally only with `.coverage(local: true)` or
    /// `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`; `0` turns local selection off whatever the manifest says.
    static func selectsHere(config: Tuist, isCI: Bool, environment: [String: String]) -> Bool {
        if isCI { return true }
        switch environment["TUIST_TEST_SELECTIVE_TESTING_LOCAL"]?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "1", "true", "yes": return true
        case "0", "false", "no": return false
        default: return config.testInsights.selectiveTesting?.local ?? false
        }
    }

    /// `recordsEvidence` says whether the run records evidence (`TestCoverageEvidenceService.records(config:)`): a
    /// selection that doesn't is told it refreshes nothing, as on the other clients.
    static func logTestImpactOutcome(_ outcome: TestImpactOutcome?, recordsEvidence: Bool = true) {
        switch outcome {
        case nil:
            return
        case let .selected(selection, skippedModules):
            // A run that counted nothing (hashing skipped every module before the baseline was confirmed) has
            // nothing to add to the selective testing line.
            guard selection.requested != 0 else { return }
            // The server's counts include the tests in the modules hashing skipped.
            let counts = [
                selection.selected
                    .map { selected in
                        selection.requested.map { "\(selected) of \($0) tests selected" } ?? "\(selected) selected"
                    },
                selection.skipped.map { "\($0) skipped by hashing or coverage" },
            ].compactMap { $0 }.joined(separator: ", ")
            let skipped = skippedModules.isEmpty ? "" : " No test selected in: \(skippedModules.joined(separator: ", "))."
            Logger.current.notice("Coverage-based test selection: \(counts.isEmpty ? "tests selected" : counts).\(skipped)")
            if !recordsEvidence {
                Logger.current.notice(
                    "This run records no evidence (it needs coverage upload scoped to tests), so the tests it passes are selected again until a run that records evidence passes them."
                )
            }
        case .fallback where outcome?.runsEveryTest == true:
            Logger.current.notice("Every test runs, as the project's branch rules decide for this branch.")
        case let .fallback(_, reason, matchedPath, dirtyPaths, _):
            // A completion warning, not a notice mid-run: a dirty checkout that turns selection off is
            // easy to miss otherwise. The server reports most dirty checkouts as the tracked file they
            // changed, so the dirty files show whenever there are any.
            let path = matchedPath.map { " (\($0))" } ?? ""
            let dirty = dirtyPaths == [matchedPath].compactMap { $0 } ? nil : Self.dirtyDetail(dirtyPaths)
            AlertController.current.warning(.alert(
                "Coverage-based test selection not applied: \(reason?.rawValue ?? "unknown reason")\(path). Every test of the targets selective testing left ran.\(dirty.map { " Uncommitted changes in the checkout: \($0)." } ?? "")"
            ))
        }
    }

    /// Says which coverage scope the run follows when the project's branch rules chose it
    /// (`TestCoverageEvidenceService.answeredScope(_:config:)`) and the run collects coverage.
    static func logAnsweredCoverageScope(_ answered: String?, config: Tuist) {
        guard UploadResultBundleService.uploadsCoverage(config: config),
              let scope = TestCoverageEvidenceService.answeredScope(answered, config: config)
        else { return }
        let level = scope == .test ? "records what each test executed" : "reports run-level coverage"
        Logger.current.notice("The run \(level), as the project's branch rules decide.")
    }

    /// Up to five of the files that made the checkout dirty, so a CI log shows the cause.
    static func dirtyDetail(_ paths: [String]) -> String? {
        guard !paths.isEmpty else { return nil }
        let shown = paths.sorted().prefix(5)
        let rest = paths.count - shown.count
        return shown.joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
    }

    // MARK: - Quarantine

    private func fetchQuarantinedTests(
        skipQuarantine: Bool,
        config: Tuist
    ) async throws -> (muted: [TestIdentifier], skipped: [TestIdentifier]) {
        guard !skipQuarantine, let fullHandle = config.fullHandle else {
            return ([], [])
        }
        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)
        async let mutedTask = testCaseListService.listAllTestCases(
            fullHandle: fullHandle, serverURL: serverURL, state: .muted
        )
        async let skippedTask = testCaseListService.listAllTestCases(
            fullHandle: fullHandle, serverURL: serverURL, state: .skipped
        )
        let muted: [TestIdentifier]
        let skipped: [TestIdentifier]
        do {
            (muted, skipped) = try await (mutedTask, skippedTask)
        } catch {
            AlertController.current.warning(
                .alert("Failed to fetch quarantined tests: \(error.localizedDescription). Running all tests.")
            )
            return ([], [])
        }
        let total = muted.count + skipped.count
        if total > 0 {
            Logger.current.notice(
                "Found \(total) quarantined test(s): \(muted.count) muted, \(skipped.count) skipped",
                metadata: .subsection
            )
        }
        return (muted, skipped)
    }

    private func testTargetTags(in graph: Graph) -> [String: Set<String>] {
        graph.projects.values.flatMap(\.targets.values)
            .filter(\.product.testsBundle)
            .reduce(into: [:]) { result, target in
                result[target.name, default: []].formUnion(target.metadata.tags)
            }
    }

    private func resolveTestTargets(
        _ testTargets: [TestIdentifier],
        targetTags: [String: Set<String>]?
    ) throws -> [TestIdentifier] {
        let resolved = try testTargets.flatMap { try $0.resolvingTargetQuery(targetTags: targetTags) }
        if !testTargets.isEmpty, resolved.isEmpty {
            throw FocusTargetsGraphMappersError.noTargetsFound
        }
        return resolved
    }

    // MARK: - Shard Execute

    // swiftlint:disable:next function_body_length function_parameter_count
    private func runShard(
        shardIndex: Int,
        noUpload: Bool,
        schemeName: String?,
        path: AbsolutePath,
        config: Tuist,
        deviceName: String?,
        platform: String?,
        osVersion: String?,
        rosetta: Bool,
        resultBundlePath: AbsolutePath?,
        derivedDataPath: String?,
        retryCount _: Int,
        testTargets requestedTestTargets: [TestIdentifier],
        skipTestTargets requestedSkipTestTargets: [TestIdentifier],
        testPlanConfiguration: TestPlanConfiguration?,
        passthroughXcodeBuildArguments: [String],
        runId: String,
        shardReference: String?,
        shardPlanId: String?,
        shardArchivePath: AbsolutePath?,
        quarantinedTests: [TestIdentifier],
        mode: TestProcessingMode,
        stressNewTests: StressNewTestsMode?
    ) async throws {
        guard let fullHandle = config.fullHandle else {
            throw TestServiceError.shardingRequiresFullHandle
        }

        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)
        let localTestProductsPath = testProductsPathFromArguments(passthroughXcodeBuildArguments, relativeTo: path)
        let shard = try await shardService.shard(
            shardIndex: shardIndex,
            fullHandle: fullHandle,
            serverURL: serverURL,
            reference: shardReference,
            shardPlanId: shardPlanId,
            testProductsPath: localTestProductsPath,
            testProductsArchivePath: shardArchivePath
        )

        let testTargets: [TestIdentifier]
        let skipTestTargets: [TestIdentifier]
        do {
            let targetTags = shard.selectiveTestingGraph?.testTargetTags
            testTargets = try resolveTestTargets(requestedTestTargets, targetTags: targetTags)
            skipTestTargets = try requestedSkipTestTargets.flatMap { try $0.resolvingTargetQuery(targetTags: targetTags) }
        } catch {
            await cleanUpTestProducts(at: shard.testProductsPath, localTestProductsPath: localTestProductsPath)
            throw error
        }

        let hashUploadStorage = try await selectiveTestHashUploadStorage(noUpload: noUpload, config: config)

        let runResultBundlePath =
            try cacheDirectoriesProvider
                .cacheDirectory(for: .runs)
                .appending(components: runId, "\(Constants.resultBundleName).xcresult")

        let resultBundlePath = try await self.resultBundlePath(
            runResultBundlePath: runResultBundlePath,
            passedResultBundlePath: resultBundlePath,
            config: config
        )

        let (derivedDataPath, ownedDerivedDataPath) = try await testWithoutBuildingDerivedDataPaths(
            derivedDataPath,
            runId: runId,
            passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
            config: config
        )

        await RunMetadataStorage.current.restoreMetadata(from: shard.testProductsPath)
        if let coverageScope = shard.coverageScope {
            await RunMetadataStorage.current.update(testImpactCoverageScope: coverageScope)
        }

        // A shard run is restricted from four directions, and all four would otherwise go out as
        // `-only-testing`, which xcodebuild runs the union of: a shard scoped to a whole module
        // would run it whole however narrow the request was. The build job's restriction has to be
        // restored from the products, since this runner is usually a separate job that repeats
        // neither it nor anything else from the build command.
        let passthroughOnlyTestIdentifiers = XcodeBuildTestCommandService.testIdentifiers(
            for: "-only-testing",
            in: passthroughXcodeBuildArguments
        )
        let requestRestrictions = [
            shard.selectiveTestingGraph?.requestedTestIdentifiers ?? [],
            testTargets.map(\.description),
            passthroughOnlyTestIdentifiers,
        ]
        let restrictions = [shard.testIdentifiers] + requestRestrictions
        let onlyTestIdentifiers = ShardTestSelection.onlyTestIdentifiers(restrictions)
        if onlyTestIdentifiers.isEmpty, restrictions.contains(where: { !$0.isEmpty }) {
            Logger.current.notice(
                "Shard \(shardIndex) holds no tests the run asked for, finishing early.",
                metadata: .section
            )
            await cleanUpTestProducts(at: shard.testProductsPath, localTestProductsPath: localTestProductsPath)
            return
        }

        let testImpactSkipList = TestImpactSkipList(shard.skippedTests)
        let xcodebuildArguments = try await buildTestWithoutBuildingArguments(
            testProductsPath: shard.testProductsPath,
            testTargets: [],
            skipTestTargets: skipTestTargets,
            shardTestIdentifiers: onlyTestIdentifiers,
            shardSkipTestIdentifiers: shard.skipTestIdentifiers + testImpactSkipList.modules,
            testPlanConfiguration: testPlanConfiguration,
            deviceName: deviceName,
            platform: platform,
            osVersion: osVersion,
            rosetta: rosetta,
            resultBundlePath: resultBundlePath,
            derivedDataPath: derivedDataPath,
            passthroughXcodeBuildArguments: Self.removingOnlyTesting(passthroughXcodeBuildArguments)
        )

        var testError: Error?

        do {
            let testImpactEnvironment = try await testImpactSkipList.environment(
                directory: fileSystem.makeTemporaryDirectory(prefix: "test-impact"),
                fileSystem: fileSystem
            )
            try await XcodeBuildEnvironment.$additionalVariables.withValue(
                XcodeBuildEnvironment.additionalVariables.merging(testImpactEnvironment) { _, new in new }
            ) {
                try await runCollectingCoverage(
                    arguments: xcodebuildArguments,
                    resultBundlePath: resultBundlePath,
                    config: config
                )
            }
        } catch {
            testError = error
        }

        let summary = mode == .local || stressNewTests != nil
            ? await testSummary(resultBundlePath: resultBundlePath, quarantinedTests: quarantinedTests)
            : nil
        // A shard partitions the suite, so a new test is stressed by whichever shard ran it and
        // the union across shards is exactly the set of new tests this run added.
        let stressResult = await stressNewTestsIfNeeded(
            mode: stressNewTests,
            action: .testWithoutBuilding,
            summary: summary,
            firstPassFailed: summary?.status != .passed,
            config: config,
            mutedTests: quarantinedTests,
            stressPass: stressPassWithoutBuilding(
                testProductsPath: shard.testProductsPath,
                testPlanConfiguration: testPlanConfiguration,
                deviceName: deviceName,
                platform: platform,
                osVersion: osVersion,
                rosetta: rosetta,
                derivedDataPath: derivedDataPath,
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
            )
        )
        await uploadResultBundleIfNeeded(
            testSummary: mode == .local ? summary : nil,
            resultBundlePath: resultBundlePath,
            projectDerivedDataDirectory: derivedDataPath,
            config: config,
            action: .testWithoutBuilding,
            scheme: schemeName,
            quarantinedTests: quarantinedTests,
            shardPlanId: shard.shardPlanId,
            shardIndex: shardIndex,
            mode: mode,
            onlyTestIdentifiers: testTargets.map(\.description),
            skipTestIdentifiers: skipTestTargets.map(\.description),
            stressNewTests: stressResult,
            // The run's selective-testing hits weren't skipped by this shard.
            selectiveTestingTargets: [],
            xcodebuildArguments: passthroughXcodeBuildArguments
        )
        await removeOwnedDerivedData(ownedDerivedDataPath)

        if let selectiveTestingGraph = shard.selectiveTestingGraph {
            // A target the plan split across shards is stored only once every shard holding part of it
            // passed its part. One this shard holds whole is stored once it passed, unless the request
            // narrowed it. Tests coverage-based selection skipped count as verified at this hash, so a
            // target whose other tests passed is stored, and so is one coverage skipped whole once the
            // shard passed.
            let requestedTestIdentifiers = ShardTestSelection.onlyTestIdentifiers(requestRestrictions)
            let storable = { (names: Set<String>) in
                requestedTestIdentifiers.isEmpty
                    ? names
                    : names.intersection(Self.fullyRunTestTargetNames(requestedTestIdentifiers))
            }
            let moduleOutcomes = await moduleOutcomes(resultBundlePath: resultBundlePath)
            let passingNames = passingTargetNames(
                moduleOutcomes: moduleOutcomes,
                runInFull: testError == nil
                    ? testTargetNamesRunInFull(
                        xcodebuildArguments: xcodebuildArguments,
                        selectiveTestingGraph: selectiveTestingGraph
                    )
                    : [],
                withholding: stressResult
            )
            // Products planned before split targets were recorded keep storing what this shard passed. A
            // record for another plan can't say which shards this plan split a target across.
            let splitTestTargets = selectiveTestingGraph.splitTestTargets
            if splitTestTargets == nil || splitTestTargets?.shardPlanId == shard.shardPlanId {
                let shardIndicesBySplitTarget = splitTestTargets?.shardIndices ?? [:]
                try await storeSuccessfulTestHashesFromGraph(
                    selectiveTestingGraph: selectiveTestingGraph,
                    passingTargetNames: storable(passingNames)
                        .filter { shardIndicesBySplitTarget[$0] == nil }
                        .union(storable(testError == nil ? Set(testImpactSkipList.modules) : [])),
                    cacheStorage: hashUploadStorage
                )
                try await storeSplitTestTargetHashes(
                    passedTargetNames: storable(
                        splitTargetNamesWhosePartPassed(
                            Set(shardIndicesBySplitTarget.filter { $0.value.contains(shardIndex) }.keys),
                            moduleOutcomes: moduleOutcomes,
                            shardPassed: testError == nil
                        )
                    )
                    .subtracting(stressResult?.withheldTargetNames ?? []),
                    shardIndicesBySplitTarget: shardIndicesBySplitTarget,
                    shardPlanId: shard.shardPlanId,
                    shardIndex: shardIndex,
                    selectiveTestingGraph: selectiveTestingGraph,
                    cacheStorage: hashUploadStorage
                )
            }
        }

        try await copyResultBundlePathIfNeeded(
            runResultBundlePath: runResultBundlePath,
            resultBundlePath: resultBundlePath
        )
        await cleanUpTestProducts(at: shard.testProductsPath, localTestProductsPath: localTestProductsPath)

        try await finishTestWithoutBuilding(
            testError: testError,
            resultBundlePath: resultBundlePath,
            quarantinedTests: quarantinedTests,
            stressResult: stressResult
        )
    }

    /// The derived data a `test-without-building` run uses, and the part of it the run owns.
    ///
    /// Without a `-derivedDataPath`, `test-without-building` writes the run's profile under the
    /// default DerivedData, in a folder whose hash follows the products' location: a shard extracts
    /// them to a fresh directory, so nothing could find it again. A run that uploads coverage writes
    /// into one of its own instead, removed once the run is uploaded.
    private func testWithoutBuildingDerivedDataPaths(
        _ derivedDataPath: String?,
        runId: String,
        passthroughXcodeBuildArguments: [String],
        config: Tuist
    ) async throws -> (path: AbsolutePath?, owned: AbsolutePath?) {
        if let derivedDataPath {
            return (try await Environment.current.pathRelativeToWorkingDirectory(derivedDataPath), nil)
        }
        guard UploadResultBundleService.uploadsCoverage(config: config),
              !passthroughXcodeBuildArguments.contains("-derivedDataPath")
        else { return (nil, nil) }
        let owned = try cacheDirectoriesProvider
            .cacheDirectory(for: .runs)
            .appending(components: runId, "DerivedData")
        return (owned, owned)
    }

    private func removeOwnedDerivedData(_ path: AbsolutePath?) async {
        guard let path else { return }
        try? await fileSystem.remove(path)
    }

    /// Runs `test-without-building` the way `testScheme` runs its test action: the coverage evidence
    /// is recorded and the run's coverage exported as soon as it ends, failed or not, before a
    /// stress pass replaces the profile both read. The profile is under the arguments'
    /// `-derivedDataPath`, whether it came from `--derived-data-path` or after `--`.
    private func runCollectingCoverage(
        arguments: [String],
        resultBundlePath: AbsolutePath?,
        config: Tuist
    ) async throws {
        let currentWorkingDirectory = try await Environment.current.currentWorkingDirectory()
        let derivedDataPath = try passedValue(for: "-derivedDataPath", arguments: arguments).map {
            try AbsolutePath(validating: $0, relativeTo: currentWorkingDirectory)
        }
        let destination: String? = if let passedDestination = passedValue(for: "-destination", arguments: arguments) {
            await platformDestination(passedDestination)
        } else {
            nil
        }
        await RunMetadataStorage.current
            .update(testPlatform: destination.flatMap(XcodeGraph.Platform.init(xcodebuildDestination:)))
        let session = await testCoverageEvidenceService.prepare(
            platform: destination.flatMap(TestCoverageEvidencePlatform.init(destination:)),
            config: TestCoverageEvidenceService.config(
                config, answeredScope: await RunMetadataStorage.current.testImpactCoverageScope
            )
        )
        let runStartedAt = Date()
        var runError: Error?
        do {
            try await XcodeBuildEnvironment.$additionalVariables.withValue(
                XcodeBuildEnvironment.additionalVariables.merging(session?.environment ?? [:]) { _, new in new }
            ) {
                try await xcodebuildController.run(arguments: arguments)
            }
        } catch {
            runError = error
        }
        // The export first: the evidence reads it to tell which targets the run measured.
        _ = await coverageExportService.export(
            resultBundlePath: resultBundlePath,
            derivedDataDirectory: derivedDataPath,
            config: config,
            runStartedAt: runStartedAt
        )
        if let session {
            _ = await testCoverageEvidenceService.record(
                session: session,
                resultBundlePath: resultBundlePath,
                derivedDataDirectory: derivedDataPath
            )
        }
        if let runError { throw runError }
    }

    /// Rethrows the `test-without-building` failure unless every failing test is muted, in which
    /// case the run passes as it does on the scheme path.
    private func finishTestWithoutBuilding(
        testError: Error?,
        resultBundlePath: AbsolutePath?,
        quarantinedTests: [TestIdentifier],
        stressResult: StressNewTestsResult?
    ) async throws {
        if let testError {
            guard await onlyQuarantinedTestsFailed(resultBundlePath: resultBundlePath, quarantinedTests: quarantinedTests)
            else { throw testError }
        }

        if let stressResult, stressResult.blocks {
            throw StressNewTestsError.blocked(stressResult.blockingCandidates)
        }

        if testError != nil {
            AlertController.current.success(
                .alert("The project tests ran successfully (including \(quarantinedTests.count) quarantined test(s))")
            )
        } else {
            AlertController.current.success(.alert("The project tests ran successfully"))
        }
    }

    private func onlyQuarantinedTestsFailed(
        resultBundlePath: AbsolutePath?,
        quarantinedTests: [TestIdentifier]
    ) async -> Bool {
        guard !quarantinedTests.isEmpty,
              let resultBundlePath,
              (try? await fileSystem.exists(resultBundlePath)) == true,
              let testStatuses = try? await xcResultService.parseTestStatuses(path: resultBundlePath)
        else { return false }
        return testQuarantineService.onlyQuarantinedTestsFailed(
            testStatuses: testStatuses,
            quarantinedTests: quarantinedTests
        )
    }

    /// Only Tuist-owned products (downloaded or extracted for this shard) are cleaned up;
    /// user-provided local products (passed via `-testProductsPath`) are left in place.
    private func cleanUpTestProducts(at path: AbsolutePath, localTestProductsPath: AbsolutePath?) async {
        guard localTestProductsPath == nil else { return }
        try? await fileSystem.remove(path)
    }

    // MARK: - Test Without Building (from bundle)

    // swiftlint:disable:next function_body_length function_parameter_count
    private func runTestWithoutBuildingFromBundle(
        schemeName: String?,
        testProductsPath: AbsolutePath,
        noUpload: Bool,
        config: Tuist,
        deviceName: String?,
        platform: String?,
        osVersion: String?,
        rosetta: Bool,
        resultBundlePath: AbsolutePath?,
        derivedDataPath: String?,
        testTargets: [TestIdentifier],
        skipTestTargets: [TestIdentifier],
        testPlanConfiguration: TestPlanConfiguration?,
        passthroughXcodeBuildArguments: [String],
        runId: String,
        quarantinedTests: [TestIdentifier],
        mode: TestProcessingMode,
        stressNewTests: StressNewTestsMode?
    ) async throws {
        Logger.current.notice(
            "Skipping project generation, using selective testing graph from .xctestproducts bundle...",
            metadata: .section
        )

        let selectiveTestingGraphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        let selectiveTestingGraph: SelectiveTestingGraph = try await fileSystem.readJSONFile(
            at: selectiveTestingGraphPath
        )

        let testTargets = try resolveTestTargets(testTargets, targetTags: selectiveTestingGraph.testTargetTags)
        let skipTestTargets = try skipTestTargets.flatMap {
            try $0.resolvingTargetQuery(targetTags: selectiveTestingGraph.testTargetTags)
        }

        await RunMetadataStorage.current.restoreMetadata(from: testProductsPath)

        let hashUploadStorage = try await selectiveTestHashUploadStorage(noUpload: noUpload, config: config)

        let runResultBundlePath =
            try cacheDirectoriesProvider
                .cacheDirectory(for: .runs)
                .appending(components: runId, "\(Constants.resultBundleName).xcresult")

        let resultBundlePath = try await self.resultBundlePath(
            runResultBundlePath: runResultBundlePath,
            passedResultBundlePath: resultBundlePath,
            config: config
        )

        let (derivedDataPath, ownedDerivedDataPath) = try await testWithoutBuildingDerivedDataPaths(
            derivedDataPath,
            runId: runId,
            passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
            config: config
        )

        // This job did not build the products and usually repeats nothing from the build command, so
        // the restriction the build ran under is restored from the bundle and narrowed by whatever
        // this job asked for on top.
        let passthroughOnlyTestIdentifiers = XcodeBuildTestCommandService.testIdentifiers(
            for: "-only-testing",
            in: passthroughXcodeBuildArguments
        )
        let restrictions = [
            selectiveTestingGraph.requestedTestIdentifiers,
            testTargets.map(\.description),
            passthroughOnlyTestIdentifiers,
        ]
        let requestedTestIdentifiers = ShardTestSelection.onlyTestIdentifiers(restrictions)
        if requestedTestIdentifiers.isEmpty, restrictions.contains(where: { !$0.isEmpty }) {
            throw TestServiceError.requestedTestsNotInProducts(
                requested: testTargets.map(\.description) + passthroughOnlyTestIdentifiers,
                built: selectiveTestingGraph.requestedTestIdentifiers
            )
        }
        let onlyTestIdentifiers = selectiveTestingGraph.builtTestTargetNames.map { builtTestTargetNames in
            requestedTestIdentifiers.filter { builtTestTargetNames.contains(Self.testTargetName(of: $0)) }
        } ?? requestedTestIdentifiers

        let xcodebuildArguments = try await buildTestWithoutBuildingArguments(
            testProductsPath: testProductsPath,
            testTargets: [],
            skipTestTargets: skipTestTargets,
            shardTestIdentifiers: onlyTestIdentifiers,
            testPlanConfiguration: testPlanConfiguration,
            deviceName: deviceName,
            platform: platform,
            osVersion: osVersion,
            rosetta: rosetta,
            resultBundlePath: resultBundlePath,
            derivedDataPath: derivedDataPath,
            passthroughXcodeBuildArguments: Self.removingOnlyTesting(passthroughXcodeBuildArguments)
        )

        let requestedTestPlan = testPlanConfiguration?.testPlan
        let requestedTestPlanOrScheme = requestedTestPlan ?? schemeName
        var selectiveTestingSkippedEverySelectedTest = !requestedTestIdentifiers.isEmpty && onlyTestIdentifiers.isEmpty
        if !selectiveTestingSkippedEverySelectedTest,
           let requestedTestPlanOrScheme,
           selectiveTestingGraph.attemptedTestPlans.contains(requestedTestPlanOrScheme)
        {
            selectiveTestingSkippedEverySelectedTest = try await !bundleHasXCTestRun(
                for: requestedTestPlanOrScheme,
                isTestPlan: requestedTestPlan != nil,
                in: testProductsPath
            )
        }
        if selectiveTestingSkippedEverySelectedTest {
            if let requestedTestPlanOrScheme {
                let timer = clock.startTimer()
                try await uploadSkippedTestSummary(
                    schemeName: requestedTestPlanOrScheme,
                    config: config,
                    timer: timer,
                    coverageEnabled: Self.coverageEnabled(
                        testAction: nil,
                        xcodebuildArguments: passthroughXcodeBuildArguments,
                        config: config
                    )
                )
            }
            AlertController.current.success(
                .alert("All selected tests matched previously successful hashes, skipping execution")
            )
            return
        }

        var testError: Error?

        do {
            // The build pruned the modules coverage skipped whole; single tests are skipped in the
            // test process.
            var testImpactEnvironment: [String: String] = [:]
            if let testImpactSkip = await RunMetadataStorage.current.testImpactSkip {
                testImpactEnvironment = try await TestImpactSkipList(identifiers: testImpactSkip).environment(
                    directory: fileSystem.makeTemporaryDirectory(prefix: "test-impact"),
                    fileSystem: fileSystem
                )
            }
            try await XcodeBuildEnvironment.$additionalVariables.withValue(
                XcodeBuildEnvironment.additionalVariables.merging(testImpactEnvironment) { _, new in new }
            ) {
                try await runCollectingCoverage(
                    arguments: xcodebuildArguments,
                    resultBundlePath: resultBundlePath,
                    config: config
                )
            }
        } catch {
            testError = error
        }

        let summary = mode == .local || stressNewTests != nil
            ? await testSummary(resultBundlePath: resultBundlePath, quarantinedTests: quarantinedTests)
            : nil
        let stressResult = await stressNewTestsIfNeeded(
            mode: stressNewTests,
            action: .testWithoutBuilding,
            summary: summary,
            firstPassFailed: summary?.status != .passed,
            config: config,
            mutedTests: quarantinedTests,
            stressPass: stressPassWithoutBuilding(
                testProductsPath: testProductsPath,
                testPlanConfiguration: testPlanConfiguration,
                deviceName: deviceName,
                platform: platform,
                osVersion: osVersion,
                rosetta: rosetta,
                derivedDataPath: derivedDataPath,
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
            )
        )
        await uploadResultBundleIfNeeded(
            testSummary: mode == .local ? summary : nil,
            resultBundlePath: resultBundlePath,
            projectDerivedDataDirectory: derivedDataPath,
            config: config,
            action: .testWithoutBuilding,
            scheme: schemeName,
            quarantinedTests: quarantinedTests,
            mode: mode,
            onlyTestIdentifiers: testTargets.map(\.description),
            skipTestIdentifiers: skipTestTargets.map(\.description),
            stressNewTests: stressResult,
            xcodebuildArguments: passthroughXcodeBuildArguments
        )
        await removeOwnedDerivedData(ownedDerivedDataPath)

        let passingNames = passingTargetNames(
            moduleOutcomes: await moduleOutcomes(resultBundlePath: resultBundlePath),
            runInFull: testError == nil
                ? testTargetNamesRunInFull(
                    xcodebuildArguments: xcodebuildArguments,
                    selectiveTestingGraph: selectiveTestingGraph
                )
                : [],
            withholding: stressResult
        )
        // The modules coverage skipped whole were pruned when the products were built, so they're
        // stored once the run passed, as the ones whose other tests passed are.
        let coverageSkippedNames = testError == nil ? await Self.testImpactSkippedTargetNames() : []
        let storableNames = passingNames.union(coverageSkippedNames)
        try await storeSuccessfulTestHashesFromGraph(
            selectiveTestingGraph: selectiveTestingGraph,
            passingTargetNames: onlyTestIdentifiers.isEmpty
                ? storableNames
                : storableNames.intersection(Self.fullyRunTestTargetNames(onlyTestIdentifiers)),
            cacheStorage: hashUploadStorage
        )

        try await copyResultBundlePathIfNeeded(
            runResultBundlePath: runResultBundlePath,
            resultBundlePath: resultBundlePath
        )

        try await finishTestWithoutBuilding(
            testError: testError,
            resultBundlePath: resultBundlePath,
            quarantinedTests: quarantinedTests,
            stressResult: stressResult
        )
    }

    /// The stress pass for the paths that execute prebuilt products: the same
    /// `test-without-building` invocation the first pass used, narrowed to the candidates
    /// and repeated, with the caller's own selection and repetition options dropped.
    private func stressPassWithoutBuilding(
        testProductsPath: AbsolutePath,
        testPlanConfiguration: TestPlanConfiguration?,
        deviceName: String?,
        platform: String?,
        osVersion: String?,
        rosetta: Bool,
        derivedDataPath: AbsolutePath?,
        passthroughXcodeBuildArguments: [String]
    ) -> StressNewTestsPass {
        { [self] identifiers, repetitions, stressResultBundlePath in
            let arguments = try await buildTestWithoutBuildingArguments(
                testProductsPath: testProductsPath,
                testTargets: identifiers,
                skipTestTargets: [],
                testPlanConfiguration: testPlanConfiguration,
                deviceName: deviceName,
                platform: platform,
                osVersion: osVersion,
                rosetta: rosetta,
                resultBundlePath: stressResultBundlePath,
                derivedDataPath: derivedDataPath,
                passthroughXcodeBuildArguments: Self.stressPassthroughArguments(passthroughXcodeBuildArguments)
            ) + ["-test-iterations", "\(repetitions)", "-test-repetition-relaunch-enabled", "YES"]
            try await xcodebuildController.run(arguments: arguments)
        }
    }

    private func testProductsPathFromArguments(_ arguments: [String], relativeTo path: AbsolutePath) -> AbsolutePath? {
        guard let index = arguments.firstIndex(of: "-testProductsPath"),
              arguments.indices.contains(index + 1)
        else { return nil }
        let value = arguments[index + 1]
        if let absolute = try? AbsolutePath(validating: value) {
            return absolute
        }
        return try? AbsolutePath(validating: value, relativeTo: path)
    }

    private func xctestrunPathFromArguments(_ arguments: [String], relativeTo path: AbsolutePath) -> AbsolutePath? {
        guard let index = arguments.firstIndex(of: "-xctestrun"),
              arguments.indices.contains(index + 1)
        else { return nil }
        let value = arguments[index + 1]
        if let absolute = try? AbsolutePath(validating: value) {
            return absolute
        }
        return try? AbsolutePath(validating: value, relativeTo: path)
    }

    /// Locates the directory that holds a persisted `selective-testing-graph.json`, either as
    /// contents of a `.xctestproducts` bundle passed via `-testProductsPath`, or alongside a raw
    /// `.xctestrun` file passed via `-xctestrun`. Returning a value lets `test --without-building`
    /// take the bundle fast path and skip project generation.
    ///
    /// Precedence matches xcodebuild's own input-mode precedence: if `-testProductsPath` is
    /// present it owns the test products, so we must only ever read a graph from that bundle. We
    /// never fall through to a `-xctestrun` sibling in that case, because doing so could pair the
    /// build products from the bundle with a graph computed for unrelated test-run configuration.
    private func selectiveTestingBundlePath(
        passthroughXcodeBuildArguments: [String],
        relativeTo path: AbsolutePath
    ) async throws -> AbsolutePath? {
        if let testProductsPath = testProductsPathFromArguments(passthroughXcodeBuildArguments, relativeTo: path) {
            if try await fileSystem.exists(testProductsPath.appending(component: SelectiveTestingGraph.fileName)) {
                return testProductsPath
            }
            return nil
        }
        if let xctestrunPath = xctestrunPathFromArguments(passthroughXcodeBuildArguments, relativeTo: path) {
            let siblingDirectory = xctestrunPath.parentDirectory
            if try await fileSystem.exists(siblingDirectory.appending(component: SelectiveTestingGraph.fileName)) {
                return siblingDirectory
            }
        }
        return nil
    }

    private func buildTestWithoutBuildingArguments(
        testProductsPath: AbsolutePath,
        testTargets: [TestIdentifier],
        skipTestTargets: [TestIdentifier],
        shardTestIdentifiers: [String] = [],
        shardSkipTestIdentifiers: [String] = [],
        testPlanConfiguration: TestPlanConfiguration?,
        deviceName: String?,
        platform: String?,
        osVersion: String?,
        rosetta: Bool,
        resultBundlePath: AbsolutePath?,
        derivedDataPath: AbsolutePath?,
        passthroughXcodeBuildArguments: [String]
    ) async throws -> [String] {
        var arguments = ["test-without-building"]
        if !passthroughXcodeBuildArguments.contains("-testProductsPath"),
           !passthroughXcodeBuildArguments.contains("-xctestrun")
        {
            arguments += ["-testProductsPath", testProductsPath.pathString]
        }

        for testTarget in testTargets {
            arguments += ["-only-testing", testTarget.description]
        }
        for shardTestIdentifier in shardTestIdentifiers {
            arguments += ["-only-testing", shardTestIdentifier]
        }
        // The catch-all shard carries no `-only-testing` and instead skips every suite assigned to
        // other shards, so it runs everything not explicitly assigned (newly added or un-enumerated
        // suites included). Without applying these, `tuist test` sharding runs the wrong set.
        for shardSkipTestIdentifier in shardSkipTestIdentifiers {
            arguments += ["-skip-testing", shardSkipTestIdentifier]
        }
        for skipTarget in skipTestTargets {
            arguments += ["-skip-testing", skipTarget.description]
        }
        if let testPlanConfiguration {
            arguments += ["-testPlan", testPlanConfiguration.testPlan]
        }

        if !passthroughXcodeBuildArguments.contains("-destination") {
            let destination = try await destination(
                arguments: passthroughXcodeBuildArguments,
                deviceName: deviceName,
                osVersion: osVersion
            )
            if let destination {
                arguments += [
                    "-destination",
                    platformDestination("id=\(destination.device.udid)", simulator: destination),
                ]
            } else if let platform {
                let buildPlatform = try XcodeGraph.Platform.from(commandLineValue: platform)
                arguments += ["-destination", buildPlatform.xcodebuildPlatformDestination]
            }
        }

        if rosetta {
            arguments += ["-arch", "x86_64"]
        }

        if let resultBundlePath {
            arguments += ["-resultBundlePath", resultBundlePath.pathString]
        }

        if let derivedDataPath {
            arguments += ["-derivedDataPath", derivedDataPath.pathString]
        }

        arguments += passthroughXcodeBuildArguments
        return arguments
    }

    /// The derived data xcodebuild builds into: `--derived-data-path`, else `-derivedDataPath`
    /// after `--`, else the workspace's default one.
    private func projectDerivedDataDirectory(
        derivedDataPath: AbsolutePath?,
        passthroughXcodeBuildArguments: [String],
        workspacePath: AbsolutePath
    ) async -> AbsolutePath? {
        if let derivedDataPath { return derivedDataPath }
        if let passthroughDerivedDataPath = try? await xcodeBuildAgumentParser
            .parse(passthroughXcodeBuildArguments)
            .derivedDataPath
        {
            return passthroughDerivedDataPath
        }
        return try? await derivedDataLocator.locate(for: workspacePath)
    }

    private func resolveTestProductsPath(
        passthroughXcodeBuildArguments: [String],
        derivedDataPath: AbsolutePath?,
        relativeTo path: AbsolutePath
    ) async throws -> AbsolutePath {
        if let testProductsPath = testProductsPathFromArguments(
            passthroughXcodeBuildArguments,
            relativeTo: path
        ) {
            return testProductsPath
        }

        guard let derivedDataPath else {
            throw TestServiceError.testProductsNotFound
        }
        let buildProductsPath = derivedDataPath.appending(components: "Build", "Products")
        let matches = try await fileSystem
            .glob(directory: buildProductsPath, include: ["*.xctestproducts"])
            .collect()
        let pathsWithDates = try await matches
            .concurrentCompactMap { path -> (path: AbsolutePath, date: Date)? in
                guard let metadata = try? await fileSystem.fileMetadata(at: path) else { return nil }
                return (path, metadata.lastModificationDate)
            }
        guard let match = pathsWithDates.sorted(by: { $0.date > $1.date }).first?.path else {
            throw TestServiceError.testProductsNotFound
        }
        return match
    }

    private func computeSelectiveTestingGraph(
        mapperEnvironment: MapperEnvironment,
        graph: Graph,
        schemes: [Scheme],
        testPlanConfiguration: TestPlanConfiguration?,
        requestedTestIdentifiers: [TestIdentifier]
    ) -> SelectiveTestingGraph {
        let targetTags = testTargetTags(in: mapperEnvironment.initialGraph ?? graph)
        let builtTestTargetNames = Set(
            schemes.flatMap {
                testActionTargetReferences(scheme: $0, testPlanConfiguration: testPlanConfiguration, action: .build)
            }
            .map(\.name)
        ).sorted()
        guard let initialGraph = mapperEnvironment.initialGraph else {
            let attemptedTestPlans = attemptedTestPlans(
                schemes: schemes,
                testPlanConfiguration: testPlanConfiguration
            )
            return SelectiveTestingGraph(
                testTargetHashes: [:],
                attemptedTestPlans: attemptedTestPlans,
                requestedTestIdentifiers: requestedTestIdentifiers.map(\.description),
                testTargetTags: targetTags,
                builtTestTargetNames: builtTestTargetNames
            )
        }

        let graphTraverser = GraphTraverser(graph: initialGraph)
        let initialSchemes = graphTraverser.schemes()
        let matchingSchemes = initialSchemes.filter { initialScheme in
            schemes.contains(where: { $0.name == initialScheme.name })
        }
        let attemptedTestPlans = attemptedTestPlans(
            schemes: matchingSchemes,
            testPlanConfiguration: testPlanConfiguration
        )
        let allTestTargets = matchingSchemes.flatMap {
            testActionTargetReferences(scheme: $0, testPlanConfiguration: testPlanConfiguration, action: .build)
        }
        .compactMap { ref -> GraphTarget? in
            guard let project = initialGraph.projects[ref.projectPath],
                  let target = project.targets[ref.name]
            else { return nil }
            return GraphTarget(path: ref.projectPath, target: target, project: project)
        }

        let testTargetHashes: [String: String] = allTestTargets.reduce(into: [:]) { result, testTarget in
            if let hash = mapperEnvironment.targetTestHashes[testTarget.path]?[testTarget.target.name] {
                result[testTarget.target.name] = hash
            }
        }

        return SelectiveTestingGraph(
            testTargetHashes: testTargetHashes,
            attemptedTestPlans: attemptedTestPlans,
            requestedTestIdentifiers: requestedTestIdentifiers.map(\.description),
            testTargetTags: targetTags,
            builtTestTargetNames: builtTestTargetNames
        )
    }

    private func attemptedTestPlans(
        schemes: [Scheme],
        testPlanConfiguration: TestPlanConfiguration?
    ) -> [String] {
        if let testPlan = testPlanConfiguration?.testPlan {
            return [testPlan]
        }
        var names: [String] = []
        var seen: Set<String> = []
        for scheme in schemes {
            let plans = scheme.testAction?.testPlans ?? []
            if plans.isEmpty {
                if seen.insert(scheme.name).inserted {
                    names.append(scheme.name)
                }
            } else {
                for plan in plans where seen.insert(plan.name).inserted {
                    names.append(plan.name)
                }
            }
        }
        return names
    }

    private func bundleHasXCTestRun(
        for planOrSchemeName: String,
        isTestPlan: Bool,
        in testProductsPath: AbsolutePath
    ) async throws -> Bool {
        let xctestrunPaths = try await fileSystem
            .glob(directory: testProductsPath, include: ["**/*.xctestrun"])
            .collect()
        return xctestrunPaths.contains { path in
            let basename = path.basenameWithoutExt
            if isTestPlan {
                // With test plans Xcode emits `<plan>.xctestrun`.
                return basename == planOrSchemeName
            }
            // Without plans Xcode emits `<scheme>_<destination>.xctestrun`.
            return basename == planOrSchemeName || basename.hasPrefix("\(planOrSchemeName)_")
        }
    }

    /// Resolves the cache storage that receives successful selective-test hashes. When `noUpload`
    /// is set, hashes are kept local-only instead of persisted to the remote cache (the `--no-upload`
    /// flag). This is an upload target only — do not use it for cache reads, or `--no-upload` would
    /// silently route the read to local storage too.
    private func selectiveTestHashUploadStorage(noUpload: Bool, config: Tuist) async throws -> CacheStoring {
        noUpload
            ? try await cacheStorageFactory.cacheLocalStorage()
            : try await cacheStorageFactory.cacheStorageFallingBackToLocal(config: config)
    }

    /// A hash that didn't reach the remote cache only costs another run the tests it could have skipped,
    /// so a failed upload doesn't fail the test run. While snapshots run, the hashes wait for the snapshot
    /// verdict (`SnapshotsTestRunner.hashStoresAwaitingVerdict`).
    private func storeTestHashes(
        _ items: [CacheStorableItem: [AbsolutePath]],
        cacheStorage: CacheStoring
    ) async throws {
        if let deferrals = SnapshotsTestRunner.hashStoresAwaitingVerdict {
            await deferrals.append { try await Self.storeTestHashes(items, cacheStorage: cacheStorage) }
            return
        }
        try await Self.storeTestHashes(items, cacheStorage: cacheStorage)
    }

    private static func storeTestHashes(
        _ items: [CacheStorableItem: [AbsolutePath]],
        cacheStorage: CacheStoring
    ) async throws {
        do {
            _ = try await cacheStorage.store(items, cacheCategory: .selectiveTests)
        } catch let error as CacheUploadError {
            for failure in error.failures {
                AlertController.current.warning(
                    .alert("Failed to upload \(failure.item.name) with hash \(failure.item.hash): \(failure.reason)")
                )
            }
        }
    }

    private func storeSuccessfulTestHashesFromGraph(
        selectiveTestingGraph: SelectiveTestingGraph,
        passingTargetNames: Set<String>,
        cacheStorage: CacheStoring
    ) async throws {
        let cacheableItems: [CacheStorableItem: [AbsolutePath]] = passingTargetNames
            .compactMap { name -> (CacheStorableItem, [AbsolutePath])? in
                guard let hash = selectiveTestingGraph.testTargetHashes[name] else { return nil }
                return (CacheStorableItem(name: name, hash: hash), [])
            }
            .reduce(into: [:]) { $0[$1.0] = $1.1 }

        guard !cacheableItems.isEmpty else { return }
        try await storeTestHashes(cacheableItems, cacheStorage: cacheStorage)
    }

    /// The split targets whose part on this shard passed: every test case of it the shard ran passed, or
    /// it ran none. A shard that ran none of a target can still fail before running it, so that counts
    /// only when the shard passed or its failure is a test case that failed.
    private func splitTargetNamesWhosePartPassed(
        _ targetNames: Set<String>,
        moduleOutcomes: [String: Bool]?,
        shardPassed: Bool
    ) -> Set<String> {
        let failureIsATestCase = moduleOutcomes?.values.contains(false) ?? false
        return targetNames.filter { name in
            switch moduleOutcomes?[name] {
            case let passed?: passed
            case nil: shardPassed || failureIsATestCase
            }
        }
    }

    /// Records this shard's passed part of each split target in the selective-tests cache, then stores the
    /// target's hash once every shard holding part of it recorded theirs. The parts are keyed by the plan,
    /// so a rerun of the plan's failed shards completes the target.
    ///
    /// Shards finishing together each record their part before looking for the others', so once a cache
    /// serves what was written to it, at least one of them sees every part. One that can't read them
    /// stores nothing, which only costs the next run the target's tests.
    private func storeSplitTestTargetHashes(
        passedTargetNames: Set<String>,
        shardIndicesBySplitTarget: [String: [Int]],
        shardPlanId: String,
        shardIndex: Int,
        selectiveTestingGraph: SelectiveTestingGraph,
        cacheStorage: CacheStoring
    ) async throws {
        let targets = passedTargetNames.compactMap { name in
            selectiveTestingGraph.testTargetHashes[name].map { (name: name, hash: $0) }
        }
        guard !targets.isEmpty else { return }

        let store: @Sendable () async throws -> Void = {
            func part(_ target: (name: String, hash: String), shardIndex: Int) -> CacheStorableItem {
                CacheStorableItem(
                    name: "\(target.name)-shard-\(shardIndex)",
                    hash: "\(target.hash)-\(shardPlanId)-\(shardIndex)".md5
                )
            }

            try await Self.storeTestHashes(
                Dictionary(uniqueKeysWithValues: targets.map { (part($0, shardIndex: shardIndex), [AbsolutePath]()) }),
                cacheStorage: cacheStorage
            )
            let otherParts = targets.flatMap { target in
                (shardIndicesBySplitTarget[target.name] ?? [])
                    .filter { $0 != shardIndex }
                    .map { part(target, shardIndex: $0) }
            }
            let recordedParts = Set(
                ((try? await cacheStorage.fetch(Set(otherParts), cacheCategory: .selectiveTests)) ?? [:]).keys
                    .map { CacheStorableItem(name: $0.name, hash: $0.hash) }
            )
            let completed = targets.filter { target in
                (shardIndicesBySplitTarget[target.name] ?? [])
                    .allSatisfy { $0 == shardIndex || recordedParts.contains(part(target, shardIndex: $0)) }
            }
            guard !completed.isEmpty else { return }
            try await Self.storeTestHashes(
                Dictionary(uniqueKeysWithValues: completed.map { (CacheStorableItem(name: $0.name, hash: $0.hash), []) }),
                cacheStorage: cacheStorage
            )
        }
        if let deferrals = SnapshotsTestRunner.hashStoresAwaitingVerdict {
            await deferrals.append(store)
        } else {
            try await store()
        }
    }

    /// The modules that passed, minus any with a new test case the gate found flaky.
    ///
    /// A candidate passed the first pass by construction, so its module is in the passing set
    /// however the reruns went. Banking its hash would let the next run skip the module, report no
    /// test cases for it, and exit green: in `enforce` with no change to the branch, in `report`
    /// with the warning gone after one run.
    private func passingTargetNames(
        moduleOutcomes: [String: Bool]?,
        runInFull: Set<String> = [],
        withholding stressResult: StressNewTestsResult?
    ) -> Set<String> {
        let passing = Set((moduleOutcomes ?? [:]).filter(\.value).keys).union(runInFull)
        guard let stressResult else { return passing }
        return passing.subtracting(stressResult.withheldTargetNames)
    }

    /// The test targets a `test-without-building` invocation runs whole: the ones its `-only-testing`
    /// names whole or, without any, every test target the products hold, minus any `-skip-testing`
    /// reaches into. Once the run passes, these passed too, including targets without tests, which
    /// report no test cases for the result bundle to vouch for them; leaving those out would make
    /// them miss selective testing on every run and keep a run with nothing to test from ending early.
    private func testTargetNamesRunInFull(
        xcodebuildArguments: [String],
        selectiveTestingGraph: SelectiveTestingGraph
    ) -> Set<String> {
        let onlyTestIdentifiers = XcodeBuildTestCommandService.testIdentifiers(
            for: "-only-testing",
            in: xcodebuildArguments
        )
        let skippedTargetNames = Set(
            XcodeBuildTestCommandService.testIdentifiers(for: "-skip-testing", in: xcodebuildArguments)
                .map(Self.testTargetName(of:))
        )
        let runTargetNames: Set<String>
        if !onlyTestIdentifiers.isEmpty {
            runTargetNames = Self.fullyRunTestTargetNames(onlyTestIdentifiers)
        } else if let testPlan = passedValue(for: "-testPlan", arguments: xcodebuildArguments),
                  selectiveTestingGraph.attemptedTestPlans != [testPlan]
        {
            // The products may hold the targets of other plans, which this one doesn't run.
            runTargetNames = []
        } else {
            runTargetNames = Set(selectiveTestingGraph.builtTestTargetNames ?? [])
        }
        return runTargetNames.subtracting(skippedTargetNames)
    }

    /// Whether every test case the result bundle holds for a module passed, for each module it holds test
    /// cases for. Nil when the bundle can't be read.
    private func moduleOutcomes(resultBundlePath: AbsolutePath?) async -> [String: Bool]? {
        guard let resultBundlePath else { return nil }
        let rootDirectory = try? await rootDirectory()
        guard let rootDirectory,
              let testSummary = try? await xcResultService.parse(path: resultBundlePath, rootDirectory: rootDirectory)
        else { return nil }

        let testCasesByModule = testSummary.testCases.compactMap { testCase in testCase.module.map { ($0, testCase) } }
        return Dictionary(grouping: testCasesByModule, by: \.0)
            .mapValues { testCases in testCases.allSatisfy { $0.1.status != .failed } }
    }

    // MARK: - Helpers

    // swiftlint:disable:next function_body_length
    private func testSchemes(
        _ schemes: [Scheme],
        graph: Graph,
        mapperEnvironment: MapperEnvironment,
        cacheStorage: CacheStoring,
        clean: Bool,
        noUpload: Bool,
        configuration: String?,
        version: Version?,
        deviceName: String?,
        platform: String?,
        action: XcodeBuildTestAction,
        rosetta: Bool,
        resultBundlePath: AbsolutePath?,
        passedResultBundlePath: AbsolutePath?,
        derivedDataPath: AbsolutePath?,
        retryCount: Int,
        testTargets: [TestIdentifier],
        skipTestTargets: [TestIdentifier],
        testPlanConfiguration: TestPlanConfiguration?,
        passthroughXcodeBuildArguments: [String],
        config: Tuist,
        quarantinedTests: [TestIdentifier],
        mode: TestProcessingMode = .local,
        stressNewTests: StressNewTestsMode? = nil,
        destinationSimulator: SimulatorDeviceAndRuntime? = nil
    ) async throws -> Bool {
        let graphTraverser = GraphTraverser(graph: graph)

        guard !schemes.isEmpty else {
            return false
        }

        let uploadCacheStorage: CacheStoring
        if noUpload {
            uploadCacheStorage = try await cacheStorageFactory.cacheLocalStorage()
        } else {
            uploadCacheStorage = cacheStorage
        }

        let passthroughSkippedTargetNames = passthroughSkippedTestTargetNames(passthroughXcodeBuildArguments)
        let testSchemeRuns = schemes.compactMap { testScheme -> (scheme: Scheme, testTargets: [TestIdentifier])? in
            let testSchemeTargetNames = Set(
                testActionTargetReferences(
                    scheme: testScheme,
                    testPlanConfiguration: testPlanConfiguration,
                    action: action
                )
                .map(\.name)
            )
            let runnableTestTargetNames = testSchemeTargetNames.subtracting(passthroughSkippedTargetNames)
            if runnableTestTargetNames.isEmpty {
                return nil
            }

            let testSchemeTestTargets = testTargets.filter {
                runnableTestTargetNames.contains($0.target)
            }

            if !testTargets.isEmpty, testSchemeTestTargets.isEmpty {
                return nil
            }

            return (scheme: testScheme, testTargets: testSchemeTestTargets)
        }

        guard !testSchemeRuns.isEmpty else {
            return false
        }

        let runningMultipleSchemes = testSchemeRuns.count > 1
        var perSchemeResultBundlePaths: [AbsolutePath] = []
        // Stored once every scheme has run: schemes can share a test target, and a hash stored after
        // an earlier scheme would survive a later scheme's gate finding a flaky new test in it.
        var passingTestTargets: [GraphTarget] = []
        var stressWithheldTargetNames = Set<String>()
        func storePassingTestHashes() async throws {
            guard !passingTestTargets.isEmpty else { return }
            try await storeSuccessfulTestHashes(
                for: passingTestTargets.filter { !stressWithheldTargetNames.contains($0.target.name) },
                graph: graph,
                mapperEnvironment: mapperEnvironment,
                cacheStorage: uploadCacheStorage
            )
        }

        do {
            for testSchemeRun in testSchemeRuns {
                let testScheme = testSchemeRun.scheme
                let xctestrunTestTargets: [TestIdentifier]
                if action == .testWithoutBuilding,
                   passthroughXcodeBuildArguments.contains("-xctestrun"),
                   testSchemeRun.testTargets.isEmpty
                {
                    xctestrunTestTargets = try testActionTargetReferences(
                        scheme: testScheme,
                        testPlanConfiguration: testPlanConfiguration,
                        action: action
                    )
                    .map { try TestIdentifier(target: $0.name) }
                } else {
                    xctestrunTestTargets = testSchemeRun.testTargets
                }
                let testSchemeResultBundlePath = schemeResultBundlePath(
                    resultBundlePath,
                    schemeName: testScheme.name,
                    runningMultipleSchemes: runningMultipleSchemes
                )
                if runningMultipleSchemes, let testSchemeResultBundlePath {
                    perSchemeResultBundlePaths.append(testSchemeResultBundlePath)
                }
                let fullyRunTargetNames = fullyRunTestTargetNames(
                    scheme: testScheme,
                    requestedTestTargets: testSchemeRun.testTargets,
                    testPlanConfiguration: testPlanConfiguration,
                    action: action,
                    passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
                )
                // Coverage-based selection pruned the modules it skipped whole from the generated
                // scheme, so they come from the initial graph, within what the run asked for.
                let selections = testSchemeRun.testTargets.map(\.description)
                    + XcodeBuildTestCommandService.testIdentifiers(for: "-only-testing", in: passthroughXcodeBuildArguments)
                let skippedByCoverage = await Self.testImpactSkippedTargetNames()
                let coverageSkippedNames = (
                    selections.isEmpty
                        ? skippedByCoverage
                        : skippedByCoverage.intersection(Self.fullyRunTestTargetNames(selections))
                ).subtracting(passthroughSkippedTestTargetNames(passthroughXcodeBuildArguments))
                let coverageSkippedTargets = initialTestTargets(
                    mapperEnvironment: mapperEnvironment,
                    schemes: [testScheme],
                    testPlanConfiguration: testPlanConfiguration,
                    action: action
                ).filter { coverageSkippedNames.contains($0.target.name) }

                do {
                    try await self.testScheme(
                        scheme: testScheme,
                        graphTraverser: graphTraverser,
                        clean: clean,
                        configuration: configuration,
                        version: version,
                        deviceName: deviceName,
                        platform: platform,
                        action: action,
                        rosetta: rosetta,
                        resultBundlePath: testSchemeResultBundlePath,
                        derivedDataPath: derivedDataPath,
                        retryCount: retryCount,
                        testTargets: xctestrunTestTargets,
                        skipTestTargets: skipTestTargets,
                        testPlanConfiguration: testPlanConfiguration,
                        passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
                        config: config,
                        quarantinedTests: quarantinedTests,
                        mode: mode,
                        stressNewTests: stressNewTests,
                        destinationSimulator: destinationSimulator,
                        selectiveTestingTargets: Set(
                            initialTestTargets(
                                mapperEnvironment: mapperEnvironment,
                                schemes: [testScheme],
                                testPlanConfiguration: testPlanConfiguration,
                                action: action
                            )
                        ),
                        stressWithheldTargetNames: &stressWithheldTargetNames
                    )
                } catch {
                    if error is StressNewTestsError {
                        throw error
                    }
                    let failure = try await testSchemeFailure(
                        error,
                        scheme: testScheme,
                        resultBundlePath: testSchemeResultBundlePath,
                        graph: graph,
                        testPlanConfiguration: testPlanConfiguration,
                        action: action,
                        quarantinedTests: quarantinedTests
                    )
                    passingTestTargets += failure.passingTestTargets
                        .filter { fullyRunTargetNames.contains($0.target.name) }
                    if failure.onlyQuarantinedTestsFailed {
                        continue
                    }
                    throw error
                }

                if action != .build {
                    passingTestTargets += testActionTargets(
                        for: [testScheme], testPlanConfiguration: testPlanConfiguration, graph: graph, action: action
                    )
                    .filter { fullyRunTargetNames.contains($0.target.name) }
                    passingTestTargets += coverageSkippedTargets
                }
            }
        } catch {
            try? await storePassingTestHashes()
            // Assemble the requested result bundle from whatever schemes produced one before
            // rethrowing, so consumers of a fixed `--result-bundle-path` still find it on failure.
            try? await assembleRequestedResultBundle(
                from: perSchemeResultBundlePaths,
                resultBundlePath: resultBundlePath,
                passedResultBundlePath: passedResultBundlePath
            )
            throw error
        }

        try await storePassingTestHashes()

        try await assembleRequestedResultBundle(
            from: perSchemeResultBundlePaths,
            resultBundlePath: resultBundlePath,
            passedResultBundlePath: passedResultBundlePath
        )

        let verb =
            switch action {
            case .test, .testWithoutBuilding:
                "ran"
            case .build:
                "built"
            }

        if !quarantinedTests.isEmpty {
            AlertController.current.success(
                .alert("The project tests \(verb) successfully (including \(quarantinedTests.count) quarantined test(s))")
            )
        } else {
            AlertController.current.success(.alert("The project tests \(verb) successfully"))
        }

        return true
    }

    /// The test targets of a failed scheme whose test cases all passed, and whether the failures were
    /// all quarantined, so the run carries on. Rethrows `error` when the result bundle can't tell.
    private func testSchemeFailure(
        _ error: Error,
        scheme: Scheme,
        resultBundlePath: AbsolutePath?,
        graph: Graph,
        testPlanConfiguration: TestPlanConfiguration?,
        action: XcodeBuildTestAction,
        quarantinedTests: [TestIdentifier]
    ) async throws -> (passingTestTargets: [GraphTarget], onlyQuarantinedTestsFailed: Bool) {
        guard action != .build, let resultBundlePath else { throw error }

        guard try await fileSystem.exists(resultBundlePath) else { throw error }

        let testStatuses = try await xcResultService.parseTestStatuses(path: resultBundlePath)
        guard !testStatuses.testCases.isEmpty else { throw error }

        let testTargets = testActionTargets(
            for: [scheme], testPlanConfiguration: testPlanConfiguration, graph: graph, action: action
        )

        let passingModuleNames = testStatuses.passingModuleNames()
        return (
            passingTestTargets: testTargets.filter { passingModuleNames.contains($0.target.name) },
            onlyQuarantinedTestsFailed: testQuarantineService.onlyQuarantinedTestsFailed(
                testStatuses: testStatuses,
                quarantinedTests: quarantinedTests
            )
        )
    }

    private func updateTestServiceAnalytics(
        mapperEnvironment: MapperEnvironment,
        schemes: [Scheme],
        testPlanConfiguration: TestPlanConfiguration?,
        action: XcodeBuildTestAction,
        testTargets: [TestIdentifier],
        skipTestTargets: [TestIdentifier],
        passthroughXcodeBuildArguments: [String]
    ) async {
        // Targets the invocation filtered out never run, so reporting them would record them as misses.
        let requestedTargetNames = Set(
            testTargets.map(\.target)
                + XcodeBuildTestCommandService.testIdentifiers(for: "-only-testing", in: passthroughXcodeBuildArguments)
                .compactMap { try? TestIdentifier(string: $0).target }
        )
        let skippedTargetNames = Self.wholeTargetNames(skipTestTargets)
            .union(passthroughSkippedTestTargetNames(passthroughXcodeBuildArguments))
        let initialTestTargets = initialTestTargets(
            mapperEnvironment: mapperEnvironment,
            schemes: schemes,
            testPlanConfiguration: testPlanConfiguration,
            action: action
        )
        .filter {
            (requestedTargetNames.isEmpty || requestedTargetNames.contains($0.target.name))
                && !skippedTargetNames.contains($0.target.name)
        }

        await RunMetadataStorage.current.update(
            selectiveTestingCacheItems: initialTestTargets.reduce(into: [:]) { result, element in
                guard let hash = mapperEnvironment.targetTestHashes[element.path]?[
                    element.target.name
                ]
                else { return }
                let cacheItem =
                    mapperEnvironment.targetTestCacheItems[element.path]?[element.target.name]
                        ?? CacheItem(
                            name: element.target.name,
                            hash: hash,
                            source: .miss,
                            cacheCategory: .selectiveTests
                        )
                result[element.path, default: [:]][element.target.name] = cacheItem
            }
        )
    }

    private func copyResultBundlePathIfNeeded(
        runResultBundlePath: AbsolutePath?,
        resultBundlePath: AbsolutePath?
    ) async throws {
        if let runResultBundlePath, let resultBundlePath, runResultBundlePath != resultBundlePath {
            guard try await fileSystem.exists(resultBundlePath) else { return }
            if try await !fileSystem.exists(resultBundlePath.parentDirectory) {
                try await fileSystem.makeDirectory(at: resultBundlePath.parentDirectory)
            }
            try await fileSystem.copy(
                try await fileSystem.resolveSymbolicLink(resultBundlePath),
                to: runResultBundlePath.parentDirectory.appending(
                    components: "\(Constants.resultBundleName).xcresult"
                )
            )
        }
    }

    private func finishSkippedTests(
        schemes: [Scheme],
        mapperEnvironment: MapperEnvironment,
        testPlanConfiguration: TestPlanConfiguration?,
        config: Tuist,
        action: XcodeBuildTestAction,
        isSharding: Bool,
        xcodebuildArguments: [String]
    ) async throws {
        try await outputEmptyShardMatrixIfNeeded(isSharding: isSharding, action: action)

        // An empty shard matrix means no test job will follow to publish the completed run.
        guard action != .build || isSharding else { return }

        let skippedSchemes: [Scheme]
        if schemes.isEmpty, let initialGraph = mapperEnvironment.initialGraph {
            skippedSchemes = buildGraphInspector.workspaceSchemes(graphTraverser: GraphTraverser(graph: initialGraph))
        } else {
            skippedSchemes = schemes
        }

        for scheme in skippedSchemes {
            try await uploadSkippedTestSummary(
                schemeName: scheme.name,
                config: config,
                timer: clock.startTimer(),
                coverageEnabled: Self.coverageEnabled(
                    testAction: scheme.testAction,
                    xcodebuildArguments: xcodebuildArguments,
                    config: config
                ),
                selectiveTestingTargets: Set(
                    initialTestTargets(
                        mapperEnvironment: mapperEnvironment,
                        schemes: [scheme],
                        testPlanConfiguration: testPlanConfiguration,
                        action: action
                    )
                )
            )
        }
    }

    private func outputEmptyShardMatrixIfNeeded(isSharding: Bool, action: XcodeBuildTestAction) async throws {
        if isSharding, action == .build {
            try await shardMatrixOutputService.output(
                Components.Schemas.ShardPlan(
                    id: "",
                    reference: "",
                    shard_count: 0,
                    shards: [],
                    upload_url: ""
                )
            )
        }
    }

    private func shouldRunTest(
        for schemes: [Scheme],
        testPlanConfiguration: TestPlanConfiguration?,
        mapperEnvironment: MapperEnvironment,
        graph: Graph,
        action: XcodeBuildTestAction,
        requestedTestTargets: [TestIdentifier] = [],
        passthroughXcodeBuildArguments: [String] = [],
        testImpactOutcome: TestImpactOutcome? = nil,
        recordsEvidence: Bool = true
    ) -> Bool {
        let testActionTargets = testActionTargets(
            for: schemes,
            testPlanConfiguration: testPlanConfiguration,
            graph: graph,
            action: action
        )
        .map(\.target)

        if schemes.isEmpty {
            Logger.current.log(level: .info, "There are no tests to run, finishing early")
            return false
        }

        logSkippedTargets(
            testActionTargets: testActionTargets,
            schemes: schemes,
            testPlanConfiguration: testPlanConfiguration,
            mapperEnvironment: mapperEnvironment,
            action: action,
            requestedTestTargets: requestedTestTargets,
            testImpactOutcome: testImpactOutcome,
            recordsEvidence: recordsEvidence
        )

        let passthroughSkippedTargetNames = passthroughSkippedTestTargetNames(passthroughXcodeBuildArguments)
        let targetsAfterPassthroughSkip = testActionTargets
            .filter { !passthroughSkippedTargetNames.contains($0.name) }

        if targetsAfterPassthroughSkip.isEmpty, !testActionTargets.isEmpty {
            Logger.current
                .notice(
                    "All test targets selected by selective testing are excluded by -skip-testing in the xcodebuild passthrough arguments, finishing early"
                )
            return false
        }

        let testedTargetNames = targetsAfterPassthroughSkip.map(\.name).sorted()
        if !testedTargetNames.isEmpty {
            Logger.current
                .notice(
                    "Testing the following targets: \(testedTargetNames.joined(separator: ", "))"
                )
        }

        return true
    }

    private func logSkippedTargets(
        testActionTargets: [Target],
        schemes: [Scheme],
        testPlanConfiguration: TestPlanConfiguration?,
        mapperEnvironment: MapperEnvironment,
        action: XcodeBuildTestAction,
        requestedTestTargets: [TestIdentifier],
        testImpactOutcome: TestImpactOutcome?,
        recordsEvidence: Bool
    ) {
        let requestedTargetNames = Set(requestedTestTargets.map(\.target))
        let skippedByCoverage = Set(testImpactOutcome?.skippedModules ?? [])
        let skippedBySelectiveTesting = initialTestTargets(
            mapperEnvironment: mapperEnvironment,
            schemes: schemes,
            testPlanConfiguration: testPlanConfiguration,
            action: action
        )
        .filter { target in
            !testActionTargets.contains(where: {
                $0.bundleId == target.target.bundleId
            })
        }
        .filter { target in
            requestedTargetNames.isEmpty || requestedTargetNames.contains(target.target.name)
        }
        .filter { !skippedByCoverage.contains($0.target.name) }

        if !skippedBySelectiveTesting.isEmpty {
            Logger.current
                .notice(
                    "The following targets have not changed since the last successful run and will be skipped: \(skippedBySelectiveTesting.map(\.target.name).sorted().joined(separator: ", "))"
                )
        }
        Self.logTestImpactOutcome(testImpactOutcome, recordsEvidence: recordsEvidence)
    }

    /// The scheme's test targets a run executes every test of. Only these can have their selective-testing
    /// hashes stored: a target the run narrowed to some of its tests, or left out through `-only-testing`,
    /// would otherwise be skipped by later runs without its other tests ever passing.
    ///
    /// With `--test-targets` or a passthrough `-only-testing`, a target counts only when it is selected whole
    /// and no other selection narrows it. Identifiers are split on their first `/` rather than parsed, so
    /// nested suites such as `Target/Outer/Inner/test()` still narrow their target.
    private func fullyRunTestTargetNames(
        scheme: Scheme,
        requestedTestTargets: [TestIdentifier],
        testPlanConfiguration: TestPlanConfiguration?,
        action: XcodeBuildTestAction,
        passthroughXcodeBuildArguments: [String]
    ) -> Set<String> {
        let schemeTargetNames = Set(
            testActionTargetReferences(
                scheme: scheme,
                testPlanConfiguration: testPlanConfiguration,
                action: action
            ).map(\.name)
        ).subtracting(passthroughSkippedTestTargetNames(passthroughXcodeBuildArguments))

        let selections = requestedTestTargets.map(\.description)
            + XcodeBuildTestCommandService.testIdentifiers(for: "-only-testing", in: passthroughXcodeBuildArguments)
        guard !selections.isEmpty else { return schemeTargetNames }

        var wholeTargetNames = Set<String>()
        var narrowedTargetNames = Set<String>()
        for selection in selections {
            let components = selection.split(separator: "/", maxSplits: 1)
            guard let targetName = components.first.map(String.init) else { continue }
            if components.count == 1 {
                wholeTargetNames.insert(targetName)
            } else {
                narrowedTargetNames.insert(targetName)
            }
        }

        return schemeTargetNames
            .intersection(wholeTargetNames)
            .subtracting(narrowedTargetNames)
    }

    private func passthroughSkippedTestTargetNames(_ arguments: [String]) -> Set<String> {
        Self.wholeTargetNames(passthroughSkipTestingValues(arguments).compactMap { try? TestIdentifier(string: $0) })
    }

    /// Only whole-target identifiers (no `/Class` or `/Class/Method`) name a target entirely. A quarantined
    /// Swift Testing function outside a suite has a method but no class, and its target still runs.
    private static func wholeTargetNames(_ identifiers: [TestIdentifier]) -> Set<String> {
        Set(identifiers.filter { $0.class == nil && $0.method == nil }.map(\.target))
    }

    private func passthroughSkipTestingValues(_ arguments: [String]) -> [String] {
        var values: [String] = []
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            if argument == "-skip-testing", let value = iterator.next() {
                values.append(value)
            } else if argument.hasPrefix("-skip-testing:") {
                values.append(String(argument.dropFirst("-skip-testing:".count)))
            }
        }
        return values
    }

    private func initialTestTargets(
        mapperEnvironment: MapperEnvironment,
        schemes: [Scheme],
        testPlanConfiguration: TestPlanConfiguration?,
        action: XcodeBuildTestAction
    ) -> [GraphTarget] {
        guard let initialGraph = mapperEnvironment.initialGraph else { return [] }
        let initialSchemes = GraphTraverser(graph: initialGraph).schemes()
        return testActionTargets(
            for:
            initialSchemes
                .filter { initialScheme in
                    schemes.contains(where: { $0.name == initialScheme.name })
                },
            testPlanConfiguration: testPlanConfiguration,
            graph: initialGraph,
            action: action
        )
    }

    private func testActionTargets(
        for schemes: [Scheme],
        testPlanConfiguration: TestPlanConfiguration?,
        graph: Graph,
        action: XcodeBuildTestAction
    ) -> [GraphTarget] {
        return
            schemes
                .flatMap {
                    testActionTargetReferences(scheme: $0, testPlanConfiguration: testPlanConfiguration, action: action)
                }
                .compactMap {
                    guard let project = graph.projects[$0.projectPath],
                          let target = project.targets[$0.name]
                    else {
                        return nil
                    }
                    return GraphTarget(path: project.path, target: target, project: project)
                }
    }

    private func testActionTargetReferences(
        scheme: Scheme,
        testPlanConfiguration: TestPlanConfiguration?,
        action: XcodeBuildTestAction
    ) -> [TargetReference] {
        // Skipped testables are dropped because xcodebuild never runs them: counting one reports a
        // target as needing tests that can never record a result, so it stays an un-cached miss on
        // every subsequent run. On the plan-based paths this matches the test-plan filter in
        // `GraphTraverser.filterIncludedTargets` and `BuildGraphInspector.isIncluded`. Note the two
        // still diverge on the no-plan path: `BuildGraphInspector.testableTarget`'s final fallback
        // anchors on `testAction.targets.first` without consulting `isSkipped`.
        return if let testPlanConfiguration {
            scheme.testAction?.testPlans?
                .first(
                    where: { $0.name == testPlanConfiguration.testPlan }
                )?.testTargets.filter { !$0.isSkipped }.map(\.target) ?? []
        } else if action == .build, let testPlans = scheme.testAction?.testPlans {
            // If we are building a scheme that has testplans but none specified then we should return all test targets
            testPlans.flatMap(\.testTargets).filter { !$0.isSkipped }.map(\.target)
        } else if let defaultTestPlan = scheme.testAction?.testPlans?.first(where: {
            $0.isDefault
        }) {
            defaultTestPlan.testTargets.filter { !$0.isSkipped }.map(\.target)
        } else if let testActionTargets = scheme.testAction?.targets
            .filter({ !$0.isSkipped }).map(\.target),
            !testActionTargets.isEmpty
        {
            testActionTargets
        } else {
            [TargetReference]()
        }
    }

    private func storeSuccessfulTestHashes(
        for targets: [GraphTarget],
        graph _: Graph,
        mapperEnvironment: MapperEnvironment,
        cacheStorage: CacheStoring
    ) async throws {
        guard let initialGraph = mapperEnvironment.initialGraph else { return }

        let testedGraphTargets: [GraphTarget] = targets.compactMap {
            guard let project = initialGraph.projects[$0.path],
                  let target = project.targets[$0.target.name]
            else { return nil }
            return GraphTarget(path: $0.path, target: target, project: project)
        }
        try await fileSystem.runInTemporaryDirectory(prefix: "test") { _ in
            let hashes =
                testedGraphTargets
                    .filter {
                        return mapperEnvironment.targetTestCacheItems[$0.path]?[$0.target.name] == nil
                    }
                    .compactMap { graphTarget -> (target: Target, hash: String)? in
                        guard let hash = mapperEnvironment.targetTestHashes[graphTarget.path]?[
                            graphTarget.target.name
                        ]
                        else { return nil }
                        return (target: graphTarget.target, hash: hash)
                    }

            let cacheableItems: [CacheStorableItem: [AbsolutePath]] =
                hashes
                    .reduce(into: [:]) { acc, element in
                        acc[CacheStorableItem(name: element.target.name, hash: element.hash)] = [
                            AbsolutePath
                        ]()
                    }

            try await storeTestHashes(cacheableItems, cacheStorage: cacheStorage)
        }
    }

    /// - Returns: Result bundle path to use. Either passed by the user or a path in the Tuist cache
    private func resultBundlePath(
        runResultBundlePath: AbsolutePath,
        passedResultBundlePath: AbsolutePath?,
        config: Tuist
    ) async throws -> AbsolutePath? {
        if config.fullHandle == nil {
            return passedResultBundlePath
        } else {
            return passedResultBundlePath ?? runResultBundlePath
        }
    }

    private func schemeResultBundlePath(
        _ resultBundlePath: AbsolutePath?,
        schemeName: String,
        runningMultipleSchemes: Bool
    ) -> AbsolutePath? {
        guard runningMultipleSchemes, let resultBundlePath else {
            return resultBundlePath
        }

        // Always emit a `.xcresult`-suffixed per-scheme path, whether the caller
        // gave us an extension or not. `xcodebuild -resultBundlePath` writes the
        // bundle at the exact path passed, and Xcode 26 stopped adding the
        // historical `<name>` → `<name>.xcresult` symlink alongside it. Without
        // the suffix the bundle lands in a directory the server's post-upload
        // resolver does not recognise, and the run is marked failed_processing.
        let schemePathComponent = schemeName.toValidInBundleIdentifier()
        let pathComponent: String
        if let pathExtension = resultBundlePath.extension {
            pathComponent = "\(resultBundlePath.basenameWithoutExt)-\(schemePathComponent).\(pathExtension)"
        } else {
            pathComponent = "\(resultBundlePath.basename)-\(schemePathComponent).xcresult"
        }

        return resultBundlePath.parentDirectory.appending(component: pathComponent)
    }

    /// When multiple schemes run, each `xcodebuild` invocation writes to its own per-scheme result
    /// bundle (see `schemeResultBundlePath`) to avoid xcodebuild refusing to overwrite an existing
    /// `-resultBundlePath`. That means the exact path the user asked for via `--result-bundle-path`
    /// is never produced, breaking downstream consumers (and Tuist's own upload) that expect a
    /// bundle at that path. This reassembles the requested bundle from the per-scheme bundles once
    /// every scheme has run.
    private func assembleRequestedResultBundle(
        from perSchemeResultBundlePaths: [AbsolutePath],
        resultBundlePath: AbsolutePath?,
        passedResultBundlePath: AbsolutePath?
    ) async throws {
        guard let passedResultBundlePath,
              let resultBundlePath,
              resultBundlePath == passedResultBundlePath
        else { return }

        var existingPaths: [AbsolutePath] = []
        for path in perSchemeResultBundlePaths where try await fileSystem.exists(path) {
            existingPaths.append(path)
        }
        guard !existingPaths.isEmpty else { return }

        if try await fileSystem.exists(resultBundlePath) {
            try await fileSystem.remove(resultBundlePath)
        }
        if try await !fileSystem.exists(resultBundlePath.parentDirectory) {
            try await fileSystem.makeDirectory(at: resultBundlePath.parentDirectory)
        }

        if existingPaths.count == 1 {
            try await fileSystem.copy(existingPaths[0], to: resultBundlePath)
            return
        }

        do {
            try await xcResultToolController.merge(existingPaths, into: resultBundlePath)
        } catch {
            Logger.current.warning(
                "Failed to merge per-scheme result bundles into \(resultBundlePath.pathString): \(error). Falling back to the first scheme's result bundle."
            )
            if try await fileSystem.exists(resultBundlePath) {
                try await fileSystem.remove(resultBundlePath)
            }
            try await fileSystem.copy(existingPaths[0], to: resultBundlePath)
        }
    }

    // swiftlint:disable:next function_body_length
    private func testScheme(
        scheme: Scheme,
        graphTraverser: GraphTraversing,
        clean: Bool,
        configuration: String?,
        version: Version?,
        deviceName: String?,
        platform: String?,
        action: XcodeBuildTestAction,
        rosetta: Bool,
        resultBundlePath: AbsolutePath?,
        derivedDataPath: AbsolutePath?,
        retryCount: Int,
        testTargets: [TestIdentifier],
        skipTestTargets: [TestIdentifier],
        testPlanConfiguration: TestPlanConfiguration?,
        passthroughXcodeBuildArguments: [String],
        config: Tuist,
        quarantinedTests: [TestIdentifier],
        mode: TestProcessingMode = .local,
        stressNewTests: StressNewTestsMode? = nil,
        destinationSimulator: SimulatorDeviceAndRuntime? = nil,
        selectiveTestingTargets: Set<GraphTarget>,
        stressWithheldTargetNames: inout Set<String>
    ) async throws {
        Logger.current.log(
            level: .notice, "\(action.description) scheme \(scheme.name)", metadata: .section
        )
        if let testPlan = testPlanConfiguration?.testPlan,
           let testPlans = scheme.testAction?.testPlans,
           !testPlans.contains(where: { $0.name == testPlan })
        {
            throw TestServiceError.testPlanNotFound(
                scheme: scheme.name,
                testPlan: testPlan,
                existing: testPlans.map(\.name)
            )
        }
        guard let buildableTarget = buildGraphInspector.testableTarget(
            scheme: scheme,
            testPlan: testPlanConfiguration?.testPlan,
            testTargets: testTargets,
            skipTestTargets: skipTestTargets,
            graphTraverser: graphTraverser,
            action: action
        )
        else {
            if action == .build {
                Logger.current.notice(
                    "The scheme \(scheme.name) has no testable targets to build, skipping."
                )
                return
            }
            throw TestServiceError.schemeWithoutTestableTargets(
                scheme: scheme.name, testPlan: testPlanConfiguration?.testPlan
            )
        }

        let explicitPlatform = try platform.map {
            try XcodeGraph.Platform.from(commandLineValue: $0)
        }
        let destination: XcodeBuildDestination?
        let evidencePlatform: TestCoverageEvidencePlatform?
        let testPlatform: XcodeGraph.Platform?

        if let index = passthroughXcodeBuildArguments.firstIndex(of: "-destination") {
            destination = nil
            let passedDestination = passthroughXcodeBuildArguments.indices.contains(index + 1)
                ? platformDestination(passthroughXcodeBuildArguments[index + 1], simulator: destinationSimulator)
                : nil
            evidencePlatform = passedDestination.flatMap(TestCoverageEvidencePlatform.init(destination:))
            testPlatform = passedDestination.flatMap(XcodeGraph.Platform.init(xcodebuildDestination:))
        } else {
            let buildPlatform: XcodeGraph.Platform

            if let explicitPlatform {
                buildPlatform = explicitPlatform
            } else if let resolvedPlatform = Self.resolvePlatform(
                for: buildableTarget,
                scheme: scheme,
                testActionTargets: testActionTargetReferences(
                    scheme: scheme,
                    testPlanConfiguration: testPlanConfiguration,
                    action: action
                ),
                graphTraverser: graphTraverser
            ) {
                buildPlatform = resolvedPlatform
            } else {
                throw TestServiceError.unspecifiedPlatform(
                    target: buildableTarget.target.name,
                    platforms: buildableTarget.target.supportedPlatforms.map(\.rawValue).sorted()
                )
            }

            evidencePlatform = switch buildPlatform {
            case .macOS: .macOS
            case .iOS: .iOSSimulator
            case .tvOS: .tvOSSimulator
            case .watchOS: .watchOSSimulator
            case .visionOS: .visionOSSimulator
            }
            testPlatform = buildPlatform
            destination = try await XcodeBuildDestination.find(
                for: buildableTarget.target,
                on: buildPlatform,
                scheme: scheme,
                version: version,
                deviceName: deviceName,
                graphTraverser: graphTraverser,
                simulatorController: simulatorController
            )
        }

        let projectDerivedDataDirectory = await projectDerivedDataDirectory(
            derivedDataPath: derivedDataPath,
            passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
            workspacePath: graphTraverser.workspace.xcWorkspacePath
        )

        let buildArguments = buildGraphInspector.buildArguments(
            project: buildableTarget.project,
            target: buildableTarget.target,
            configuration: configuration,
            skipSigning: false
        )
        let parseSummary = mode == .local || stressNewTests != nil

        // The stress pass reruns only the candidates, in a fresh process per repetition, against the
        // products the first pass built. The caller's own repetition options are dropped so the
        // curve's count is the one xcodebuild sees.
        let stressPass: StressNewTestsPass = { identifiers, repetitions, stressResultBundlePath in
            try await xcodebuildController.test(
                .workspace(graphTraverser.workspace.xcWorkspacePath),
                scheme: scheme.name,
                clean: false,
                destination: destination,
                action: .testWithoutBuilding,
                rosetta: rosetta,
                derivedDataPath: derivedDataPath,
                resultBundlePath: stressResultBundlePath,
                arguments: buildArguments,
                retryCount: 0,
                testTargets: identifiers,
                skipTestTargets: [],
                testPlanConfiguration: testPlanConfiguration,
                passthroughXcodeBuildArguments: Self.stressPassthroughArguments(passthroughXcodeBuildArguments)
                    + ["-test-iterations", "\(repetitions)", "-test-repetition-relaunch-enabled", "YES"]
            )
        }

        // What TestCoverageAttribution recorded is reduced, and the run's coverage exported, as
        // soon as the run ends, before a stress pass runs tests over the same derived data and
        // replaces the profile both read.
        await RunMetadataStorage.current.update(testPlatform: testPlatform)
        let evidenceSession = action == .build ? nil : await testCoverageEvidenceService.prepare(
            platform: evidencePlatform,
            config: TestCoverageEvidenceService.config(
                config, answeredScope: await RunMetadataStorage.current.testImpactCoverageScope
            )
        )
        let runStartedAt = Date()
        let recordCoverageEvidence = {
            guard action != .build else { return }
            // The export first: the evidence reads it to tell which targets the run measured.
            _ = await coverageExportService.export(
                resultBundlePath: resultBundlePath,
                derivedDataDirectory: projectDerivedDataDirectory,
                config: config,
                runStartedAt: runStartedAt
            )
            if let evidenceSession {
                _ = await testCoverageEvidenceService.record(
                    session: evidenceSession,
                    resultBundlePath: resultBundlePath,
                    derivedDataDirectory: projectDerivedDataDirectory
                )
            }
        }

        do {
            try await XcodeBuildEnvironment.$additionalVariables.withValue(
                XcodeBuildEnvironment.additionalVariables.merging(evidenceSession?.environment ?? [:]) { _, new in new }
            ) {
                try await xcodebuildController.test(
                    .workspace(graphTraverser.workspace.xcWorkspacePath),
                    scheme: scheme.name,
                    clean: clean,
                    destination: destination,
                    action: action,
                    rosetta: rosetta,
                    derivedDataPath: derivedDataPath,
                    resultBundlePath: resultBundlePath,
                    arguments: buildArguments,
                    retryCount: retryCount,
                    testTargets: testTargets,
                    skipTestTargets: skipTestTargets,
                    testPlanConfiguration: testPlanConfiguration,
                    passthroughXcodeBuildArguments: UploadResultBundleService.uploadsCoverage(config: config)
                        ? AtomicCoverageCounters.adding(to: passthroughXcodeBuildArguments)
                        : passthroughXcodeBuildArguments
                )
            }
            await recordCoverageEvidence()
        } catch {
            await recordCoverageEvidence()
            await uploadBuildRunIfNeeded(
                projectDerivedDataDirectory: projectDerivedDataDirectory,
                projectPath: graphTraverser.workspace.xcWorkspacePath,
                config: config,
                scheme: scheme.name,
                configuration: configuration ?? scheme.testAction?.configurationName
            )
            let summary = parseSummary
                ? await testSummary(resultBundlePath: resultBundlePath, quarantinedTests: quarantinedTests)
                : nil
            // Only muted failures leave the masked summary green; the gate then runs as it would on a
            // passing first pass. Anything else is a failed first pass and the gate reports it skipped.
            let stressResult = await stressNewTestsIfNeeded(
                mode: stressNewTests,
                action: action,
                summary: summary,
                firstPassFailed: summary?.status != .passed,
                config: config,
                mutedTests: quarantinedTests,
                stressPass: stressPass
            )
            await uploadResultBundleIfNeeded(
                testSummary: mode == .local ? summary : nil,
                resultBundlePath: resultBundlePath,
                projectDerivedDataDirectory: projectDerivedDataDirectory,
                config: config,
                action: action,
                scheme: scheme.name,
                quarantinedTests: quarantinedTests,
                mode: mode,
                onlyTestIdentifiers: testTargets.map(\.description),
                skipTestIdentifiers: skipTestTargets.map(\.description),
                stressNewTests: stressResult,
                selectiveTestingTargets: selectiveTestingTargets,
                xcodebuildArguments: passthroughXcodeBuildArguments,
                schemeTargets: TestExecutionModeResolver.targets(scheme: scheme, testPlan: testPlanConfiguration?.testPlan)
            )
            stressWithheldTargetNames.formUnion(stressResult?.withheldTargetNames ?? [])
            if let stressResult, stressResult.blocks {
                throw StressNewTestsError.blocked(stressResult.blockingCandidates)
            }
            throw error
        }

        await uploadBuildRunIfNeeded(
            projectDerivedDataDirectory: projectDerivedDataDirectory,
            projectPath: graphTraverser.workspace.xcWorkspacePath,
            config: config,
            scheme: scheme.name,
            configuration: configuration ?? scheme.testAction?.configurationName
        )
        let summary = parseSummary
            ? await testSummary(resultBundlePath: resultBundlePath, quarantinedTests: quarantinedTests)
            : nil
        let stressResult = await stressNewTestsIfNeeded(
            mode: stressNewTests,
            action: action,
            summary: summary,
            firstPassFailed: summary == nil,
            config: config,
            mutedTests: quarantinedTests,
            stressPass: stressPass
        )
        await uploadResultBundleIfNeeded(
            testSummary: mode == .local ? summary : nil,
            resultBundlePath: resultBundlePath,
            projectDerivedDataDirectory: projectDerivedDataDirectory,
            config: config,
            action: action,
            scheme: scheme.name,
            quarantinedTests: quarantinedTests,
            mode: mode,
            onlyTestIdentifiers: testTargets.map(\.description),
            skipTestIdentifiers: skipTestTargets.map(\.description),
            stressNewTests: stressResult,
            selectiveTestingTargets: selectiveTestingTargets,
            xcodebuildArguments: passthroughXcodeBuildArguments,
            schemeTargets: TestExecutionModeResolver.targets(scheme: scheme, testPlan: testPlanConfiguration?.testPlan)
        )
        stressWithheldTargetNames.formUnion(stressResult?.withheldTargetNames ?? [])
        if let stressResult, stressResult.blocks {
            throw StressNewTestsError.blocked(stressResult.blockingCandidates)
        }
    }

    // MARK: - Stress-testing new tests

    private func stressNewTestsIfNeeded(
        mode: StressNewTestsMode?,
        action: XcodeBuildTestAction,
        summary: TestSummary?,
        firstPassFailed: Bool,
        config: Tuist,
        mutedTests: [TestIdentifier],
        stressPass: @escaping StressNewTestsPass
    ) async -> StressNewTestsResult? {
        guard let mode, action != .build, let fullHandle = config.fullHandle,
              let serverURL = try? serverEnvironmentService.url(configServerURL: config.url)
        else { return nil }
        return await stressNewTestsService.run(
            mode: mode,
            testSummary: summary,
            firstPassFailed: firstPassFailed,
            fullHandle: fullHandle,
            serverURL: serverURL,
            coverage: UploadResultBundleService.uploadsCoverage(config: config),
            mutedTests: mutedTests,
            resultBundleDirectory: try? await fileSystem.makeTemporaryDirectory(prefix: "stress-new-tests"),
            stressPass: stressPass
        )
    }

    private static let stressIncompatibleOptions: Set<String> = [
        "-resultBundlePath",
        "-test-iterations",
        "-retry-tests-on-failure",
        "-run-tests-until-failure",
        "-test-repetition-relaunch-enabled",
        "-only-testing",
        "-skip-testing",
    ]

    private static func removingOnlyTesting(_ arguments: [String]) -> [String] {
        var result: [String] = []
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            if argument == "-only-testing" {
                _ = iterator.next()
            } else if !argument.hasPrefix("-only-testing:") {
                result.append(argument)
            }
        }
        return result
    }

    private static func testTargetName(of testIdentifier: String) -> String {
        testIdentifier.split(separator: "/", maxSplits: 1).first.map(String.init) ?? testIdentifier
    }

    /// The targets coverage-based test selection skipped whole in an unsharded run, which the generated
    /// project left out. Shards read theirs from the shard.
    private static func testImpactSkippedTargetNames() async -> Set<String> {
        guard let identifiers = await RunMetadataStorage.current.testImpactSkip else { return [] }
        return Set(TestImpactSkipList(identifiers: identifiers).modules)
    }

    /// The targets `-only-testing` selects whole, without another identifier narrowing them.
    private static func fullyRunTestTargetNames(_ onlyTestIdentifiers: [String]) -> Set<String> {
        let narrowedTargetNames = Set(onlyTestIdentifiers.filter { $0.contains("/") }.map(testTargetName(of:)))
        return Set(onlyTestIdentifiers.filter { !$0.contains("/") }).subtracting(narrowedTargetNames)
    }

    /// The caller's passthrough arguments minus the ones the stress pass sets itself.
    static func stressPassthroughArguments(_ arguments: [String]) -> [String] {
        var result: [String] = []
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            if stressIncompatibleOptions.contains(argument) {
                if argument != "-retry-tests-on-failure", argument != "-run-tests-until-failure" {
                    _ = iterator.next()
                }
                continue
            }
            if stressIncompatibleOptions.contains(where: { argument.hasPrefix("\($0):") }) {
                continue
            }
            result.append(argument)
        }
        return result
    }

    private func testSummary(
        resultBundlePath: AbsolutePath?,
        quarantinedTests: [TestIdentifier]
    ) async -> TestSummary? {
        guard let resultBundlePath,
              let rootDir = try? await rootDirectory(),
              let parsed = try? await xcResultService.parse(path: resultBundlePath, rootDirectory: rootDir)
        else { return nil }
        return testQuarantineService.markQuarantinedTests(testSummary: parsed, quarantinedTests: quarantinedTests)
    }

    /// Captures a lightweight per-scheme test summary into `RunMetadataStorage` so the GitHub Actions
    /// job summary can be rendered locally, without waiting for the server to finish parsing the
    /// uploaded result bundle. Best-effort: any failure is ignored.
    private func captureTestRunReport(
        scheme: String?,
        resultBundlePath: AbsolutePath?,
        selectiveTestingTargets: Set<GraphTarget>?
    ) async {
        guard let scheme, let resultBundlePath,
              let statuses = try? await xcResultService.parseTestStatuses(path: resultBundlePath)
        else { return }

        await RunMetadataStorage.current.add(
            testRunReport: RunReportTestRun(
                scheme: scheme,
                testStatuses: statuses,
                skippedTestModules: await selectiveTestingSkippedTestModules(in: selectiveTestingTargets)
            )
        )
    }

    /// `nil` when selective testing didn't apply to `targets`, or to the whole run when `targets` is `nil`.
    private func selectiveTestingSkippedTestModules(in targets: Set<GraphTarget>?) async -> Int? {
        let cacheItems = await RunMetadataStorage.current.selectiveTestingCacheItems
        let scopedCacheItems = if let targets {
            targets.compactMap { cacheItems[$0.path]?[$0.target.name] }
        } else {
            cacheItems.values.flatMap(\.values)
        }
        guard !scopedCacheItems.isEmpty else { return nil }
        return scopedCacheItems.filter { $0.source != .miss }.count
    }

    private func uploadBuildRunIfNeeded(
        projectDerivedDataDirectory: AbsolutePath?,
        projectPath: AbsolutePath,
        config: Tuist,
        scheme: String?,
        configuration: String?
    ) async {
        guard config.fullHandle != nil,
              let projectDerivedDataDirectory,
              let mostRecentActivityLogFile = try? await xcActivityLogController.mostRecentActivityLogFile(
                  projectDerivedDataDirectory: projectDerivedDataDirectory
              )
        else { return }

        await RunMetadataStorage.current.update(buildRunId: mostRecentActivityLogFile.path.basenameWithoutExt)

        guard let uploadBuildRunService else { return }
        do {
            try await uploadBuildRunService.uploadBuildRun(
                activityLogPath: mostRecentActivityLogFile.path,
                projectPath: projectPath,
                config: config,
                scheme: scheme,
                configuration: configuration
            )
        } catch {
            AlertController.current.warning(.alert("Failed to upload build: \(error.localizedDescription)"))
        }
    }

    /// The gate writes its bundles into a directory of its own. Nothing reads them once the run
    /// has been reported, in either processing mode.
    private func removeStressResultBundles(_ stressNewTests: StressNewTestsResult?) async {
        guard let directory = stressNewTests?.resultBundlePaths.first?.parentDirectory else { return }
        try? await fileSystem.remove(directory)
    }

    /// Whether a run that skipped every test was set up to collect the coverage Tuist uploads: the
    /// passthrough `-enableCodeCoverage` wins, then the scheme's test action. A test plan decides
    /// coverage itself and isn't read, so a scheme with test plans is unknown (`nil`).
    static func coverageEnabled(testAction: TestAction?, xcodebuildArguments: [String], config: Tuist) -> Bool? {
        guard UploadResultBundleService.uploadsCoverage(config: config) else { return false }
        if let coverage = passthroughCoverage(xcodebuildArguments) { return coverage }
        guard let testAction, testAction.testPlans?.isEmpty ?? true else { return nil }
        return testAction.coverage
    }

    /// The scheme a run tests: the named one, or the autogenerated workspace scheme `tuist test` runs without a name.
    static func testedScheme(named schemeName: String?, in graph: Graph) -> Scheme? {
        let name = schemeName ?? "\(graph.workspace.name)-Workspace"
        return GraphTraverser(graph: graph).schemes().first { $0.name == name }
    }

    /// The repository's targets a run that collects coverage linked from the binary cache as plain binaries,
    /// whose code it doesn't measure. External packages are always plain and their coverage is never kept.
    static func plainRepositoryBinaries(_ items: [AbsolutePath: [String: CacheItem]], graph: Graph) -> [String] {
        items.flatMap { path, itemsByName -> [String] in
            guard let project = graph.projects[path], project.externalHash == nil else { return [] }
            return itemsByName.values.filter { $0.instrumented == false }.map(\.name)
        }.sorted()
    }

    private func warnAboutPlainRepositoryBinaries(
        _ items: [AbsolutePath: [String: CacheItem]],
        graph: Graph,
        collectsCoverage: Bool
    ) {
        guard collectsCoverage else { return }
        let targets = Self.plainRepositoryBinaries(items, graph: graph)
        guard !targets.isEmpty else { return }
        AlertController.current.warning(.alert(
            "The coverage of \(targets.joined(separator: ", ")) isn't measured: the run collects coverage, but they came from the binary cache as plain binaries.",
            takeaway: "Turn coverage on with \(.command("coverage: .coverage(enabled: true)")) in Tuist.swift's generation options, or set \(.command("TUIST_COVERAGE_ENABLED=1")), and warm the cache the same way"
        ))
    }

    private static func passthroughCoverage(_ arguments: [String]) -> Bool? {
        guard let index = arguments.lastIndex(of: "-enableCodeCoverage"), arguments.indices.contains(index + 1)
        else { return nil }
        return arguments[index + 1].uppercased() == "YES"
    }

    private static func merging(_ identifiers: [String], _ passthrough: [String]) -> [String] {
        var seen = Set<String>()
        return (identifiers + passthrough).filter { seen.insert($0).inserted }
    }

    private func uploadResultBundleIfNeeded(
        testSummary: TestSummary?,
        resultBundlePath: AbsolutePath?,
        projectDerivedDataDirectory: AbsolutePath?,
        config: Tuist,
        action: XcodeBuildTestAction,
        scheme: String? = nil,
        quarantinedTests: [TestIdentifier] = [],
        shardPlanId: String? = nil,
        shardIndex: Int? = nil,
        mode: TestProcessingMode = .local,
        onlyTestIdentifiers: [String] = [],
        skipTestIdentifiers: [String] = [],
        stressNewTests: StressNewTestsResult? = nil,
        selectiveTestingTargets: Set<GraphTarget>? = nil,
        xcodebuildArguments: [String] = [],
        schemeTargets: [String: String] = [:]
    ) async {
        guard config.fullHandle != nil, action != .build
        else { return }

        // What the caller narrowed the run to: Tuist's `--test-targets` and `--skip-test-targets`,
        // and the `-only-testing`/`-skip-testing` passed straight to xcodebuild, which a run's
        // coverage has to be marked partial for just the same. `tuist xcodebuild test` records the
        // passthrough ones already. The quarantined tests Tuist skipped aren't the caller's: they are
        // outside the suite, as `tuist xcodebuild test` records them, so coverage neither carries them
        // nor counts them as missing.
        let onlyTestIdentifiers = Self.merging(
            onlyTestIdentifiers,
            XcodeBuildTestCommandService.testIdentifiers(for: "-only-testing", in: xcodebuildArguments)
        )
        let skippedQuarantinedTests = await RunMetadataStorage.current.skippedQuarantinedTestIdentifiers
        let skipTestIdentifiers = Self.merging(
            skipTestIdentifiers.filter { !skippedQuarantinedTests.contains($0) },
            XcodeBuildTestCommandService.testIdentifiers(for: "-skip-testing", in: xcodebuildArguments)
        )

        await captureTestRunReport(
            scheme: scheme,
            resultBundlePath: resultBundlePath,
            selectiveTestingTargets: selectiveTestingTargets
        )
        _ = await testExecutionModeResolver.record(
            resultBundlePath: resultBundlePath,
            xcodebuildArguments: xcodebuildArguments,
            derivedDataPath: projectDerivedDataDirectory,
            schemeTargets: schemeTargets,
            config: config
        )

        do {
            switch mode {
            case .local:
                guard let testSummary else { break }
                _ = try await uploadResultBundleService.uploadTestSummary(
                    testSummary: testSummary,
                    resultBundlePath: resultBundlePath,
                    projectDerivedDataDirectory: projectDerivedDataDirectory,
                    config: config,
                    shardPlanId: shardPlanId,
                    shardIndex: shardIndex,
                    onlyTestIdentifiers: onlyTestIdentifiers,
                    skipTestIdentifiers: skipTestIdentifiers,
                    stressNewTests: stressNewTests?.serverPayload
                )
            case .remote:
                guard let resultBundlePath else { break }
                let buildRunId = await RunMetadataStorage.current.buildRunId
                let test = try await uploadResultBundleService.uploadResultBundle(
                    resultBundlePath: resultBundlePath,
                    config: config,
                    quarantinedTests: quarantinedTests,
                    buildRunId: buildRunId,
                    shardPlanId: shardPlanId,
                    shardIndex: shardIndex,
                    onlyTestIdentifiers: onlyTestIdentifiers,
                    skipTestIdentifiers: skipTestIdentifiers,
                    stressNewTests: stressNewTests?.serverPayload,
                    stressResultBundlePaths: stressNewTests?.resultBundlePaths ?? [],
                    scheme: scheme
                )
                await RunMetadataStorage.current.update(testRunId: test.id)
                AlertController.current.success(
                    .alert("Result bundle uploaded for processing. View at \(test.url)")
                )
            case .off:
                break
            }
        } catch {
            AlertController.current.warning(.alert("Failed to upload test results: \(error.localizedDescription)"))
        }

        await removeStressResultBundles(stressNewTests)
    }

    private func destination(
        arguments: [String],
        deviceName: String?,
        osVersion: String?
    ) async throws -> SimulatorDeviceAndRuntime? {
        if let deviceName {
            let os: XcodeGraph.Version?
            if let osVersion {
                os = XcodeGraph.Version(string: osVersion)
            } else {
                os = nil
            }
            return try await simulatorController.findAvailableDevice(
                deviceName: deviceName,
                version: os.map { TSCUtility.Version($0.major, $0.minor, $0.patch) }
            )
        }
        let parsedArguments =
            try await xcodeBuildAgumentParser
                .parse(arguments)
        if let destination = parsedArguments.destination {
            if let id = destination.id {
                return try await simulatorController.findAvailableDevice(udid: id)
            } else if let name = destination.name {
                return try await simulatorController.findAvailableDevice(
                    deviceName: name,
                    version: destination.os.map { TSCUtility.Version($0.major, $0.minor, $0.patch) }
                )
            }
        }

        return nil
    }

    private func rootDirectory() async throws -> AbsolutePath? {
        let currentWorkingDirectory = try await Environment.current.currentWorkingDirectory()
        let workingDirectory = Environment.current.workspacePath ?? currentWorkingDirectory
        if await gitController.isInGitRepository(workingDirectory: workingDirectory) {
            return try await gitController.topLevelGitDirectory(workingDirectory: workingDirectory)
        } else {
            return try await rootDirectoryLocator.locate(from: workingDirectory)
        }
    }

    /// The coverage a run that skipped every test reports: none, unless coverage-based selection
    /// decided it and the run collects coverage. Then it measured nothing on purpose, and an empty
    /// partial block says so, so the server folds its commit with every skipped test carried, as
    /// for Gradle, Mix and Cargo. A run that executed tests and lost its coverage sends none.
    static func skippedRunCoverage(coverageEnabled: Bool?, testImpactRunId: String?) -> TestRunCoverage? {
        guard coverageEnabled == true, testImpactRunId != nil else { return nil }
        return TestRunCoverage(tool: "xccov", partial: true, files: [])
    }

    private func uploadSkippedTestSummary(
        schemeName: String?,
        config: Tuist,
        timer: any ClockTimer,
        coverageEnabled: Bool?,
        selectiveTestingTargets: Set<GraphTarget>? = nil
    ) async throws {
        guard let fullHandle = config.fullHandle else { return }

        if let schemeName {
            await RunMetadataStorage.current.add(
                testRunReport: RunReportTestRun(
                    scheme: schemeName,
                    totalTests: 0,
                    skippedTests: 0,
                    failedTestNames: [],
                    ranTestModules: 0,
                    skippedTestModules: await selectiveTestingSkippedTestModules(in: selectiveTestingTargets)
                )
            )
        }

        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)
        let rootDirectory = try await rootDirectory()
        let currentWorkingDirectory = try await Environment.current.currentWorkingDirectory()
        let gitInfoDirectory = rootDirectory ?? currentWorkingDirectory

        let durationInMs = Int(timer.stop() * 1000)

        let testSummary = TestSummary(
            testPlanName: schemeName,
            status: .passed,
            duration: durationInMs,
            testModules: []
        )

        let gitInfo = try await gitController.gitInfo(workingDirectory: gitInfoDirectory)
        let ciInfo = ciController.ciInfo()
        let buildRunId = await RunMetadataStorage.current.buildRunId
        let gitHistory = await gitHistoryService.sync(
            gitInfo: gitInfo,
            workingDirectory: gitInfoDirectory,
            fullHandle: fullHandle,
            serverURL: serverURL,
            coverage: UploadResultBundleService.uploadsCoverage(config: config)
        )

        let testImpactRunId = await RunMetadataStorage.current.testImpactRunId
        let test = try await createTestService.createTest(
            fullHandle: fullHandle,
            serverURL: serverURL,
            id: nil,
            testSummary: testSummary,
            buildRunId: buildRunId,
            gitBranch: gitInfo.branch,
            gitCommitSHA: gitInfo.sha,
            gitRef: gitInfo.ref,
            gitRemoteURLOrigin: gitInfo.remoteURLOrigin,
            isCI: Environment.current.isCI,
            modelIdentifier: machineEnvironment.modelIdentifier(),
            macOSVersion: machineEnvironment.macOSVersion,
            xcodeVersion: try await xcodebuildController.version()?.description,
            ciRunId: ciInfo?.runId,
            ciProjectHandle: ciInfo?.projectHandle,
            ciHost: ciInfo?.host,
            ciProvider: ciInfo?.provider,
            shardPlanId: nil,
            shardIndex: nil,
            // Everything selective testing skipped. The run carries no modules, so it never reaches
            // the suite inventory either way.
            onlyTestIdentifiers: [],
            skipTestIdentifiers: [],
            stressNewTests: nil,
            gitHistory: gitHistory?.payload,
            coverage: Self.skippedRunCoverage(coverageEnabled: coverageEnabled, testImpactRunId: testImpactRunId),
            coverageEnabled: coverageEnabled,
            testImpactRunId: testImpactRunId
        )

        await RunMetadataStorage.current.update(testRunId: test.id)
        await gitHistoryService.uploadFiles(
            gitHistory,
            workingDirectory: gitInfoDirectory,
            fullHandle: fullHandle,
            serverURL: serverURL,
            coverage: UploadResultBundleService.uploadsCoverage(config: config)
        )
    }

    private func passedValue(for option: String, arguments: [String]) -> String? {
        guard let optionIndex = arguments.firstIndex(of: option) else { return nil }
        let valueIndex = arguments.index(after: optionIndex)
        guard arguments.endIndex > valueIndex else { return nil }
        return arguments[valueIndex]
    }

    func inferPlatformDestination(
        schemes: [Scheme],
        testPlan: String? = nil,
        graphTraverser: GraphTraversing
    ) -> String? {
        let testPlanConfiguration = testPlan.map { TestPlanConfiguration(testPlan: $0) }
        for scheme in schemes {
            guard let target = buildGraphInspector.testableTarget(
                scheme: scheme,
                testPlan: testPlan,
                testTargets: [],
                skipTestTargets: [],
                graphTraverser: graphTraverser,
                action: .build
            ) else { continue }

            guard let resolvedPlatform = Self.resolvePlatform(
                for: target,
                scheme: scheme,
                testActionTargets: testActionTargetReferences(
                    scheme: scheme,
                    testPlanConfiguration: testPlanConfiguration,
                    action: .build
                ),
                graphTraverser: graphTraverser
            ) else { continue }

            return resolvedPlatform.xcodebuildPlatformDestination
        }
        return nil
    }

    static func resolvePlatform(
        for target: GraphTarget,
        scheme: Scheme,
        testActionTargets: [TargetReference],
        graphTraverser: GraphTraversing
    ) -> XcodeGraph.Platform? {
        let targetPlatforms = target.target.supportedPlatforms
        if targetPlatforms.count == 1 {
            return targetPlatforms.first
        }

        let platformConstrainingTargets =
            (scheme.buildAction?.targets ?? [])
                + testActionTargets
        let compatibleSchemePlatformSets = platformConstrainingTargets
            .compactMap {
                graphTraverser.target(path: $0.projectPath, name: $0.name)?
                    .target
                    .supportedPlatforms
                    .intersection(targetPlatforms)
            }
            .filter { !$0.isEmpty }

        let sharedPlatforms = compatibleSchemePlatformSets.reduce(targetPlatforms) {
            $0.intersection($1)
        }
        guard sharedPlatforms.count == 1 else { return nil }
        return sharedPlatforms.first
    }

    private func xcodebuildDestination(
        for target: GraphTarget,
        scheme: Scheme,
        platform: XcodeGraph.Platform,
        version: Version?,
        deviceName: String?,
        graphTraverser: GraphTraversing
    ) async throws -> String {
        let destination = try await XcodeBuildDestination.find(
            for: target.target,
            on: platform,
            scheme: scheme,
            version: version,
            deviceName: deviceName,
            graphTraverser: graphTraverser,
            simulatorController: simulatorController
        )

        switch destination {
        case let .device(udid):
            return "\(platform.xcodebuildPlatformDestination),id=\(udid)"
        case .mac:
            return try await simulatorController.macOSDestination(catalyst: false)
        case .macCatalyst:
            return try await simulatorController.macOSDestination(catalyst: true)
        }
    }

    /// The destination with the platform of the simulator its `id=` names, for destinations that
    /// name no platform; unchanged when the id is no simulator's, such as a device's.
    private func platformDestination(_ destination: String) async -> String {
        guard xcodebuildDestinationParameter("platform", in: destination) == nil,
              let id = xcodebuildDestinationParameter("id", in: destination)
        else { return destination }
        return platformDestination(destination, simulator: try? await simulatorController.findAvailableDevice(udid: id))
    }

    /// `platformDestination(_:)` with the simulator already looked up.
    private func platformDestination(_ destination: String, simulator: SimulatorDeviceAndRuntime?) -> String {
        guard xcodebuildDestinationParameter("platform", in: destination) == nil,
              let simulator,
              xcodebuildDestinationParameter("id", in: destination) == simulator.device.udid,
              let platform = try? simulator.runtime.platform()
        else { return destination }
        return "\(platform.xcodebuildPlatformDestination),\(destination)"
    }

    private func simulatorPlatform(from destination: String) -> XcodeGraph.Platform? {
        guard let platform = xcodebuildPlatform(from: destination), platform != .macOS else { return nil }
        return platform
    }

    private func xcodebuildPlatform(from destination: String) -> XcodeGraph.Platform? {
        switch xcodebuildDestinationParameter("platform", in: destination)?.lowercased() {
        case "ios simulator":
            return .iOS
        case "macos":
            return .macOS
        case "tvos simulator":
            return .tvOS
        case "watchos simulator":
            return .watchOS
        case "visionos simulator":
            return .visionOS
        default:
            return nil
        }
    }

    private func hasConcreteDevice(in destination: String) -> Bool {
        xcodebuildDestinationParameter("id", in: destination) != nil
            || xcodebuildDestinationParameter("name", in: destination) != nil
    }

    private func xcodebuildDestinationParameter(_ parameter: String, in destination: String) -> String? {
        let expectedKey = parameter.lowercased()
        for component in destination.components(separatedBy: ",") {
            let pair = component.split(separator: "=", maxSplits: 1).map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            guard pair.count == 2 else { continue }

            let key = pair[0].lowercased()
            if key == expectedKey {
                return pair[1]
            }
        }

        return nil
    }
}

extension XcodeGraph.Platform {
    var xcodebuildPlatformDestination: String {
        switch self {
        case .iOS: "platform=iOS Simulator"
        case .macOS: "platform=macOS"
        case .tvOS: "platform=tvOS Simulator"
        case .watchOS: "platform=watchOS Simulator"
        case .visionOS: "platform=visionOS Simulator"
        }
    }
}
