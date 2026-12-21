import FileSystem
import Foundation
import Path
import TuistAlert
import TuistAutomation
import TuistCI
import TuistConfig
import TuistConfigLoader
import TuistCore
import TuistEnvironment
import TuistLoader
import TuistLogging
import TuistRootDirectoryLocator
import TuistServer
import TuistSnapshotsCommand
import TuistSupport
import TuistUniqueIDGenerator
import TuistXCActivityLog
import TuistXcodeBuildProducts
import TuistXCResultService
import XcodeGraph
import XCResultParser

struct XcodeBuildTestCommandService { // swiftlint:disable:this type_body_length
    private let fileSystem: FileSysteming
    private let xcodeBuildController: XcodeBuildControlling
    private let configLoader: ConfigLoading
    private let cacheDirectoriesProvider: CacheDirectoriesProviding
    private let uniqueIDGenerator: UniqueIDGenerating
    private let xcodeBuildArgumentParser: XcodeBuildArgumentParsing
    private let derivedDataLocator: DerivedDataLocating
    private let xcActivityLogController: XCActivityLogControlling
    private let uploadResultBundleService: UploadResultBundleServicing
    private let testExecutionModeResolver: TestExecutionModeResolving
    private let testCoverageEvidenceService: TestCoverageEvidenceServicing
    private let coverageExportService: CoverageExportServicing
    private let xcResultService: XCResultServicing
    private let rootDirectoryLocator: RootDirectoryLocating
    private let testQuarantineService: TestQuarantineServicing
    private let testCaseListService: TestCaseListServicing
    private let shardService: ShardServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let uploadBuildRunService: UploadBuildRunServicing?
    private let stressNewTestsService: StressNewTestsServicing
    private let snapshotsTestRunner: SnapshotsTestRunner
    private let testImpact: XcodeBuildTestImpact

    init(
        fileSystem: FileSysteming = FileSystem(),
        xcodeBuildController: XcodeBuildControlling = XcodeBuildController(),
        configLoader: ConfigLoading = ConfigLoader(),
        cacheDirectoriesProvider: CacheDirectoriesProviding = CacheDirectoriesProvider(),
        uniqueIDGenerator: UniqueIDGenerating = UniqueIDGenerator(),
        xcodeBuildArgumentParser: XcodeBuildArgumentParsing = XcodeBuildArgumentParser(),
        derivedDataLocator: DerivedDataLocating = DerivedDataLocator(),
        xcActivityLogController: XCActivityLogControlling = XCActivityLogController(),
        uploadResultBundleService: UploadResultBundleServicing = UploadResultBundleService(),
        testExecutionModeResolver: TestExecutionModeResolving = TestExecutionModeResolver(),
        testCoverageEvidenceService: TestCoverageEvidenceServicing = TestCoverageEvidenceService(),
        coverageExportService: CoverageExportServicing = CoverageExportService(),
        xcResultService: XCResultServicing = XCResultService(),
        rootDirectoryLocator: RootDirectoryLocating = RootDirectoryLocator(),
        testQuarantineService: TestQuarantineServicing = TestQuarantineService(),
        testCaseListService: TestCaseListServicing = TestCaseListService(),
        shardService: ShardServicing = ShardService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        uploadBuildRunService: UploadBuildRunServicing? = UploadBuildRunService(),
        stressNewTestsService: StressNewTestsServicing = StressNewTestsService(),
        snapshotsTestRunner: SnapshotsTestRunner = SnapshotsTestRunner(),
        testImpact: XcodeBuildTestImpact = XcodeBuildTestImpact()
    ) {
        self.testImpact = testImpact
        self.fileSystem = fileSystem
        self.xcodeBuildController = xcodeBuildController
        self.configLoader = configLoader
        self.cacheDirectoriesProvider = cacheDirectoriesProvider
        self.uniqueIDGenerator = uniqueIDGenerator
        self.xcodeBuildArgumentParser = xcodeBuildArgumentParser
        self.derivedDataLocator = derivedDataLocator
        self.xcActivityLogController = xcActivityLogController
        self.uploadResultBundleService = uploadResultBundleService
        self.testExecutionModeResolver = testExecutionModeResolver
        self.testCoverageEvidenceService = testCoverageEvidenceService
        self.coverageExportService = coverageExportService
        self.xcResultService = xcResultService
        self.rootDirectoryLocator = rootDirectoryLocator
        self.testQuarantineService = testQuarantineService
        self.testCaseListService = testCaseListService
        self.shardService = shardService
        self.serverEnvironmentService = serverEnvironmentService
        self.uploadBuildRunService = uploadBuildRunService
        self.stressNewTestsService = stressNewTestsService
        self.snapshotsTestRunner = snapshotsTestRunner
    }

    // swiftlint:disable:next function_body_length
    private func runTests(
        passthroughXcodebuildArguments: [String],
        skipQuarantine: Bool,
        shardIndex: Int?,
        shardReference: String?,
        shardPlanId: String?,
        shardArchivePath: AbsolutePath?,
        mode: TestProcessingMode?,
        stressNewTests: StressNewTestsMode?,
        selectiveTesting: Bool
    ) async throws {
        // Read before Tuist appends the shard's own identifiers, and before the quarantine skips: a
        // shard also narrows what runs, but it is a selection Tuist made and is already recorded on
        // the shard plan, whereas this is what the caller asked for.
        let callerOnlyTestIdentifiers = Self.testIdentifiers(for: "-only-testing", in: passthroughXcodebuildArguments)
        let callerSkipTestIdentifiers = Self.testIdentifiers(for: "-skip-testing", in: passthroughXcodebuildArguments)
        var passthroughXcodebuildArguments = passthroughXcodebuildArguments
        let (
            resultBundlePathArgs,
            resolvedResultBundlePath
        ) = try await resolveResultBundlePath(passthroughXcodebuildArguments: passthroughXcodebuildArguments)
        passthroughXcodebuildArguments.append(contentsOf: resultBundlePathArgs)

        let path = try await path(passthroughXcodebuildArguments: passthroughXcodebuildArguments)
        let config = try await configLoader.loadConfig(path: path)
        let mode = mode ?? TestProcessingMode.default(for: config.url)

        var resolvedShardPlanId: String?
        var shardTestProductsPath: AbsolutePath?
        // What coverage-based test selection skips: the shard's share of the build's selection, the
        // selection a `build-for-testing` persisted with the products, or this run's own.
        var testImpactSkipList: TestImpactSkipList?
        var shardCoverageScope: String?
        if let shardIndex, let fullHandle = config.fullHandle {
            let serverURL = try serverEnvironmentService.url(configServerURL: config.url)

            let testProductsPath: AbsolutePath?
            if let localPathString = passedValue(for: "-testProductsPath", arguments: passthroughXcodebuildArguments) {
                let currentDirectory = try await Environment.current.currentWorkingDirectory()
                testProductsPath = try AbsolutePath(validating: localPathString, relativeTo: currentDirectory)
            } else {
                testProductsPath = nil
            }

            let shard = try await shardService.shard(
                shardIndex: shardIndex,
                fullHandle: fullHandle,
                serverURL: serverURL,
                reference: shardReference,
                shardPlanId: shardPlanId,
                testProductsPath: testProductsPath,
                testProductsArchivePath: shardArchivePath
            )
            resolvedShardPlanId = shard.shardPlanId

            passthroughXcodebuildArguments = removeOption("-workspace", from: passthroughXcodebuildArguments)
            passthroughXcodebuildArguments = removeOption("-scheme", from: passthroughXcodebuildArguments)
            passthroughXcodebuildArguments = removeOption("-project", from: passthroughXcodebuildArguments)

            // Downloaded or extracted products need an explicit `-testProductsPath` (and get cleaned up
            // afterwards); user-provided local products are already referenced via the passed-through
            // `-testProductsPath` and are left in place.
            if testProductsPath == nil {
                shardTestProductsPath = shard.testProductsPath
                passthroughXcodebuildArguments += ["-testProductsPath", shard.testProductsPath.pathString]
            }

            // Selection is delegated to `-only-testing` because xctestrun-level `OnlyTestIdentifiers`
            // does not filter Swift Testing tests.
            passthroughXcodebuildArguments += shard.testIdentifiers.flatMap { ["-only-testing", $0] }
            // The catch-all shard carries no `-only-testing` and instead skips every suite assigned to
            // other shards, so it runs whatever was not explicitly assigned (newly added or un-enumerated
            // suites) rather than dropping it.
            passthroughXcodebuildArguments += shard.skipTestIdentifiers.flatMap { ["-skip-testing", $0] }
            testImpactSkipList = TestImpactSkipList(shard.skippedTests)
            shardCoverageScope = shard.coverageScope
        }

        let testedModules: [String]?
        (testImpactSkipList, testedModules) = try await resolveTestImpactSkipList(
            arguments: passthroughXcodebuildArguments,
            projectPath: path,
            config: config,
            selectiveTesting: selectiveTesting,
            sharded: shardIndex != nil,
            shardSkipList: testImpactSkipList
        )
        // The shard read carries the scope the plan's impact run chose, over what the products recorded.
        if let shardCoverageScope {
            await RunMetadataStorage.current.update(testImpactCoverageScope: shardCoverageScope)
        }
        // xcodebuild fails a run whose every test bundle is skipped, so it doesn't run at all.
        if let testImpactSkipList, let testedModules, !testedModules.isEmpty,
           Set(testedModules).isSubset(of: testImpactSkipList.modules)
        {
            Logger.current.notice("Coverage-based test selection skipped every test, finishing early.")
            await uploadSkippedRun(
                scheme: passedValue(for: "-scheme", arguments: passthroughXcodebuildArguments),
                config: config,
                mode: mode,
                shardPlanId: resolvedShardPlanId,
                shardIndex: shardIndex,
                onlyTestIdentifiers: callerOnlyTestIdentifiers,
                skipTestIdentifiers: callerSkipTestIdentifiers
            )
            await cleanUpShardArtifacts(testProductsPath: shardTestProductsPath)
            return
        }

        let xcodeBuildArguments = try await xcodeBuildArgumentParser.parse(passthroughXcodebuildArguments)
        var derivedDataPath: AbsolutePath? = xcodeBuildArguments.derivedDataPath
        if derivedDataPath == nil {
            if let projectPath = try await projectPath(xcodeBuildArguments: xcodeBuildArguments) {
                derivedDataPath = try await derivedDataLocator.locate(for: projectPath)
            }
        }

        let resultBundlePath: AbsolutePath? = resolvedResultBundlePath
        let (mutedTests, skippedTests) = try await loadQuarantinedTests(config: config, skipQuarantine: skipQuarantine)
        await RunMetadataStorage.current.update(skippedQuarantinedTestIdentifiers: Set(skippedTests.map(\.description)))
        let allQuarantinedTests = mutedTests + skippedTests
        // Modules coverage selected nothing in are skipped whole; single tests go to the skip file
        // TestCoverageAttribution reads in the test process.
        var xcodeBuildArgumentsWithSkip = passthroughXcodebuildArguments +
            (skippedTests.map(\.description) + (testImpactSkipList?.modules ?? [])).flatMap { ["-skip-testing", $0] }
        if UploadResultBundleService.uploadsCoverage(config: config) {
            xcodeBuildArgumentsWithSkip = AtomicCoverageCounters.adding(to: xcodeBuildArgumentsWithSkip)
        }
        let parseSummary = mode == .local || stressNewTests != nil

        // The stress pass reruns only the candidates against the products the first pass built, in a
        // fresh process per repetition, so the caller's action, selection and repetition options are
        // replaced while everything else passes through.
        let stressPass: StressNewTestsPass = { identifiers, repetitions, stressResultBundlePath in
            try await xcodeBuildController.run(
                arguments: Self.stressPassArguments(
                    from: passthroughXcodebuildArguments,
                    identifiers: identifiers,
                    repetitions: repetitions,
                    resultBundlePath: stressResultBundlePath
                )
            )
        }

        do {
            try await withTestImpactSkipFile(testImpactSkipList) {
                try await runCollectingCoverage(
                    arguments: xcodeBuildArgumentsWithSkip,
                    resultBundlePath: resultBundlePath,
                    derivedDataPath: derivedDataPath,
                    config: config
                )
            }
        } catch {
            if let derivedDataPath {
                await processBuildRun(
                    projectDerivedDataDirectory: derivedDataPath,
                    projectPath: path,
                    config: config,
                    passthroughXcodebuildArguments: passthroughXcodebuildArguments
                )
            }

            var testSummary: TestSummary?
            if parseSummary, let resultBundlePath {
                let rootDirectory = await rootDirectory()
                if let parsed = try await xcResultService.parse(path: resultBundlePath, rootDirectory: rootDirectory) {
                    testSummary = testQuarantineService.markQuarantinedTests(
                        testSummary: parsed,
                        quarantinedTests: mutedTests
                    )
                }
            }

            let quarantinePass: Bool
            if let testSummary {
                quarantinePass = testQuarantineService.onlyQuarantinedTestsFailed(testSummary: testSummary)
            } else if let resultBundlePath {
                let testStatuses = try await xcResultService.parseTestStatuses(path: resultBundlePath)
                quarantinePass = testQuarantineService.onlyQuarantinedTestsFailed(
                    testStatuses: testStatuses,
                    quarantinedTests: mutedTests
                )
            } else {
                quarantinePass = false
            }

            let stressResult = await stressNewTestsIfNeeded(
                mode: stressNewTests,
                summary: testSummary,
                firstPassFailed: !quarantinePass,
                config: config,
                mutedTests: mutedTests,
                stressPass: stressPass
            )

            await uploadResultBundleIfNeeded(
                testSummary: mode == .local ? testSummary : nil,
                resultBundlePath: resultBundlePath,
                projectDerivedDataDirectory: derivedDataPath,
                config: config,
                quarantinedTests: allQuarantinedTests,
                shardPlanId: resolvedShardPlanId,
                shardIndex: shardIndex,
                scheme: passedValue(for: "-scheme", arguments: passthroughXcodebuildArguments),
                mode: mode,
                onlyTestIdentifiers: callerOnlyTestIdentifiers,
                skipTestIdentifiers: callerSkipTestIdentifiers,
                stressNewTests: stressResult,
                xcodebuildArguments: passthroughXcodebuildArguments
            )

            if quarantinePass {
                if let shardTestProductsPath {
                    try? await fileSystem.remove(shardTestProductsPath)
                }
                if let stressResult, stressResult.blocks {
                    throw StressNewTestsError.blocked(stressResult.blockingCandidates)
                }
                return
            }

            try? await cleanUpShardArtifacts(testProductsPath: shardTestProductsPath)
            throw error
        }

        if let derivedDataPath {
            await processBuildRun(
                projectDerivedDataDirectory: derivedDataPath,
                projectPath: path,
                config: config,
                passthroughXcodebuildArguments: passthroughXcodebuildArguments
            )
        }

        var testSummary: TestSummary?
        if parseSummary, let resultBundlePath {
            let rootDirectory = await rootDirectory()
            if let parsed = try await xcResultService.parse(path: resultBundlePath, rootDirectory: rootDirectory) {
                testSummary = testQuarantineService.markQuarantinedTests(
                    testSummary: parsed,
                    quarantinedTests: mutedTests
                )
            }
        }
        let stressResult = await stressNewTestsIfNeeded(
            mode: stressNewTests,
            summary: testSummary,
            firstPassFailed: testSummary == nil,
            config: config,
            mutedTests: mutedTests,
            stressPass: stressPass
        )
        await uploadResultBundleIfNeeded(
            testSummary: mode == .local ? testSummary : nil,
            resultBundlePath: resultBundlePath,
            projectDerivedDataDirectory: derivedDataPath,
            config: config,
            quarantinedTests: allQuarantinedTests,
            shardPlanId: resolvedShardPlanId,
            shardIndex: shardIndex,
            scheme: passedValue(for: "-scheme", arguments: passthroughXcodebuildArguments),
            mode: mode,
            onlyTestIdentifiers: callerOnlyTestIdentifiers,
            skipTestIdentifiers: callerSkipTestIdentifiers,
            stressNewTests: stressResult,
            xcodebuildArguments: passthroughXcodebuildArguments
        )
        if let shardTestProductsPath {
            try? await fileSystem.remove(shardTestProductsPath)
        }
        if let stressResult, stressResult.blocks {
            throw StressNewTestsError.blocked(stressResult.blockingCandidates)
        }
    }

    private func cleanUpShardArtifacts(testProductsPath: AbsolutePath?) async {
        if let testProductsPath {
            try? await fileSystem.remove(testProductsPath)
        }
    }

    private func processBuildRun(
        projectDerivedDataDirectory: AbsolutePath,
        projectPath: AbsolutePath,
        config: Tuist,
        passthroughXcodebuildArguments: [String]
    ) async {
        guard let mostRecentActivityLogPath = try? await xcActivityLogController.mostRecentActivityLogFile(
            projectDerivedDataDirectory: projectDerivedDataDirectory
        )
        else { return }

        await RunMetadataStorage.current.update(buildRunId: mostRecentActivityLogPath.path.basenameWithoutExt)

        guard let uploadBuildRunService, config.fullHandle != nil else { return }
        do {
            try await uploadBuildRunService.uploadBuildRun(
                activityLogPath: mostRecentActivityLogPath.path,
                projectPath: projectPath,
                config: config,
                scheme: passedValue(for: "-scheme", arguments: passthroughXcodebuildArguments),
                configuration: passedValue(for: "-configuration", arguments: passthroughXcodebuildArguments)
            )
        } catch {
            AlertController.current.warning(.alert("Failed to upload build: \(error.localizedDescription)"))
        }
    }

    private func projectPath(xcodeBuildArguments: XcodeBuildArguments) async throws -> AbsolutePath? {
        let currentDirectory = try await Environment.current.currentWorkingDirectory()
        if let workspacePath = xcodeBuildArguments.workspacePath {
            return workspacePath
        } else if let projectPath = xcodeBuildArguments.projectPath {
            return projectPath
        } else if let xcodeProjPath = try await fileSystem.glob(
            directory: currentDirectory,
            include: ["*.xcodeproj"]
        )
        .collect()
        .first {
            return xcodeProjPath
        } else if let workspacePath = try await fileSystem.glob(
            directory: currentDirectory,
            include: ["*.xcworkspace"]
        )
        .collect()
        .first {
            return workspacePath
        } else {
            return nil
        }
    }

    private func resolveResultBundlePath(
        passthroughXcodebuildArguments: [String]
    ) async throws -> (additionalArguments: [String], resultBundlePath: AbsolutePath) {
        if let resultBundlePathString = passedValue(
            for: "-resultBundlePath",
            arguments: passthroughXcodebuildArguments
        ) {
            let currentWorkingDirectory = try await Environment.current.currentWorkingDirectory()
            let resultBundlePath = try AbsolutePath(validating: resultBundlePathString, relativeTo: currentWorkingDirectory)
            return (additionalArguments: [], resultBundlePath: resultBundlePath)
        } else {
            // With the extension: xcodebuild writes the bundle exactly there, and xccov only
            // accepts a path that ends in `.xcresult`.
            let resultBundlePath = try cacheDirectoriesProvider
                .cacheDirectory(for: .runs)
                .appending(component: "\(uniqueIDGenerator.uniqueID()).xcresult")
            return (
                additionalArguments: ["-resultBundlePath", resultBundlePath.pathString],
                resultBundlePath: resultBundlePath
            )
        }
    }
}

/// Coverage-based test selection: what a run skips, decided here or read from the build that made
/// its products.
extension XcodeBuildTestCommandService {
    /// A shard skips its share of the build's selection, `test-without-building` the selection a
    /// `build-for-testing` persisted with the products, and any other run decides its own. Also returns
    /// the test modules the run tests without the selection: the products' when it tests built
    /// products, else the scheme's, nil when they can't be read.
    private func resolveTestImpactSkipList(
        arguments: [String],
        projectPath: AbsolutePath,
        config: Tuist,
        selectiveTesting: Bool,
        sharded: Bool,
        shardSkipList: TestImpactSkipList?
    ) async throws -> (skipList: TestImpactSkipList?, testedModules: [String]?) {
        if arguments.contains("test-without-building") {
            // The build that produced the products recorded its coverage sources and, when coverage
            // selected, the impact run and its skip list.
            let currentDirectory = try await Environment.current.currentWorkingDirectory()
            if let testProductsPathString = passedValue(for: "-testProductsPath", arguments: arguments),
               let testProductsPath = try? AbsolutePath(validating: testProductsPathString, relativeTo: currentDirectory)
            {
                await RunMetadataStorage.current.restoreCoverageBuildSources(from: testProductsPath)
                await RunMetadataStorage.current.restoreMetadata(from: testProductsPath)
            } else if let xctestrunString = passedValue(for: "-xctestrun", arguments: arguments),
                      let xctestrun = try? AbsolutePath(validating: xctestrunString, relativeTo: currentDirectory),
                      await isRunMetadataCurrent(for: xctestrun)
            {
                await RunMetadataStorage.current.restoreMetadata(from: xctestrun.parentDirectory)
            }
            let skipList = if let shardSkipList { shardSkipList } else {
                await RunMetadataStorage.current.testImpactSkip.map { TestImpactSkipList(identifiers: $0) }
            }
            return (skipList, skipList == nil ? nil : await testedProductModules(arguments: arguments))
        }
        guard !sharded,
              let decision = await testImpact.decide(
                  arguments: arguments,
                  projectPath: projectPath,
                  config: config,
                  selectiveTesting: selectiveTesting
              )
        else {
            return (shardSkipList, shardSkipList == nil ? nil : await testedProductModules(arguments: arguments))
        }
        let outcome = decision.outcome
        await RunMetadataStorage.current.update(testImpactRunId: outcome.runID)
        await RunMetadataStorage.current.update(testImpactSkip: outcome.skipList?.identifiers)
        await RunMetadataStorage.current.update(testImpactCoverageScope: outcome.coverageScope)
        TestService.logAnsweredCoverageScope(outcome.coverageScope, config: config)
        TestService.logTestImpactOutcome(
            outcome,
            recordsEvidence: TestCoverageEvidenceService.records(
                config: TestCoverageEvidenceService.config(config, answeredScope: outcome.coverageScope)
            )
        )
        return (outcome.skipList, decision.testTargets)
    }

    /// The test modules of the `-testProductsPath` or `-xctestrun` products the run tests, after its
    /// `-only-testing` and `-skip-testing`, nil when there's no `.xctestrun` to read.
    private func testedProductModules(arguments: [String]) async -> [String]? {
        guard let currentDirectory = try? await Environment.current.currentWorkingDirectory() else { return nil }
        var xctestrunPath: AbsolutePath?
        if let path = passedValue(for: "-xctestrun", arguments: arguments) {
            xctestrunPath = try? AbsolutePath(validating: path, relativeTo: currentDirectory)
        } else if let path = passedValue(for: "-testProductsPath", arguments: arguments),
                  let testProductsPath = try? AbsolutePath(validating: path, relativeTo: currentDirectory)
        {
            xctestrunPath = try? await fileSystem.glob(directory: testProductsPath, include: ["**/*.xctestrun"])
                .collect().first
        }
        guard let xctestrunPath,
              let xcTestRun: XCTestRun = try? await fileSystem.readPlistFile(at: xctestrunPath)
        else { return nil }
        return XcodeBuildTestImpact.requestedModules(
            xcTestRun.testModules,
            onlyTesting: Self.testIdentifiers(for: "-only-testing", in: arguments),
            skipTesting: Self.testIdentifiers(for: "-skip-testing", in: arguments)
        )
    }

    /// Publishes the completed empty run of an invocation selection skipped entirely, as `tuist test`
    /// does, so the server folds its commit with every skipped test carried.
    private func uploadSkippedRun(
        scheme: String?,
        config: Tuist,
        mode: TestProcessingMode,
        shardPlanId: String?,
        shardIndex: Int?,
        onlyTestIdentifiers: [String],
        skipTestIdentifiers: [String]
    ) async {
        guard config.fullHandle != nil, mode != .off else { return }
        if let scheme {
            await RunMetadataStorage.current.add(testRunReport: RunReportTestRun(
                scheme: scheme, totalTests: 0, skippedTests: 0, failedTestNames: [], ranTestModules: 0, skippedTestModules: nil
            ))
        }
        do {
            _ = try await uploadResultBundleService.uploadTestSummary(
                testSummary: TestSummary(testPlanName: scheme, status: .passed, duration: 0, testModules: []),
                resultBundlePath: nil,
                projectDerivedDataDirectory: nil,
                config: config,
                shardPlanId: shardPlanId,
                shardIndex: shardIndex,
                onlyTestIdentifiers: onlyTestIdentifiers,
                skipTestIdentifiers: skipTestIdentifiers,
                stressNewTests: nil
            )
        } catch {
            AlertController.current.warning(.alert("Failed to upload test results: \(error.localizedDescription)"))
        }
    }

    /// Runs `body` with the skip file of the single tests the selection skipped, which
    /// TestCoverageAttribution reads in the test process.
    private func withTestImpactSkipFile(
        _ skipList: TestImpactSkipList?,
        _ body: () async throws -> Void
    ) async throws {
        let environment = try await skipList?.environment(
            directory: fileSystem.makeTemporaryDirectory(prefix: "test-impact"),
            fileSystem: fileSystem
        ) ?? [:]
        try await XcodeBuildEnvironment.$additionalVariables.withValue(
            XcodeBuildEnvironment.additionalVariables.merging(environment) { _, new in new },
            operation: body
        )
    }

    /// Whether the run metadata a `build-for-testing` wrote next to `xctestrun` describes it: a build
    /// made without Tuist since then replaced the `.xctestrun` and left the metadata behind.
    private func isRunMetadataCurrent(for xctestrun: AbsolutePath) async -> Bool {
        guard let metadata = try? await fileSystem.fileMetadata(
            at: xctestrun.parentDirectory.appending(component: RunMetadata.fileName)
        ),
            let xctestrunMetadata = try? await fileSystem.fileMetadata(at: xctestrun)
        else { return false }
        return xctestrunMetadata.lastModificationDate <= metadata.lastModificationDate
    }
}

/// The stress gate's own plumbing, kept out of the service's body: it is a
/// self-contained concern, and an extension keeps the type readable.
extension XcodeBuildTestCommandService {
    private func stressNewTestsIfNeeded(
        mode: StressNewTestsMode?,
        summary: TestSummary?,
        firstPassFailed: Bool,
        config: Tuist,
        mutedTests: [TestIdentifier],
        stressPass: @escaping StressNewTestsPass
    ) async -> StressNewTestsResult? {
        guard let mode, let fullHandle = config.fullHandle,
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

    private static let stressValueOptions: Set<String> = [
        "-resultBundlePath",
        "-test-iterations",
        "-test-repetition-relaunch-enabled",
        "-only-testing",
        "-skip-testing",
    ]

    private static let stressFlagOptions: Set<String> = [
        "-retry-tests-on-failure",
        "-run-tests-until-failure",
    ]

    /// The xcodebuild invocation for one stress group: the caller's arguments with the action swapped
    /// for `test-without-building`, their selection and repetition options dropped, and the group's
    /// identifiers, repetition count and result bundle appended.
    static func stressPassArguments(
        from arguments: [String],
        identifiers: [TestIdentifier],
        repetitions: Int,
        resultBundlePath: AbsolutePath
    ) -> [String] {
        var result: [String] = []
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            if argument == "test" || argument == "test-without-building", result.isEmpty {
                result.append("test-without-building")
                continue
            }
            if stressValueOptions.contains(argument) {
                _ = iterator.next()
                continue
            }
            if stressFlagOptions.contains(argument) {
                continue
            }
            if stressValueOptions.contains(where: { argument.hasPrefix("\($0):") }) {
                continue
            }
            result.append(argument)
        }
        result += identifiers.flatMap { ["-only-testing", $0.description] }
        result += [
            "-test-iterations", "\(repetitions)",
            "-test-repetition-relaunch-enabled", "YES",
            "-resultBundlePath", resultBundlePath.pathString,
        ]
        return result
    }
}

extension XcodeBuildTestCommandService {
    private func passedValue(
        for option: String,
        arguments: [String]
    ) -> String? {
        guard let optionIndex = arguments.firstIndex(of: option) else { return nil }
        let valueIndex = arguments.index(after: optionIndex)
        guard arguments.endIndex > valueIndex else { return nil }
        return arguments[valueIndex]
    }

    private func removeOption(_ option: String, from arguments: [String]) -> [String] {
        guard let index = arguments.firstIndex(of: option) else { return arguments }
        var result = arguments
        result.remove(at: index)
        if result.indices.contains(index) {
            result.remove(at: index)
        }
        return result
    }

    /// The identifiers the given option selects. xcodebuild accepts both `-only-testing ID` and
    /// `-only-testing:ID`.
    static func testIdentifiers(for option: String, in arguments: [String]) -> [String] {
        var identifiers: [String] = []
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            if argument == option, let identifier = iterator.next() {
                identifiers.append(identifier)
            } else if argument.hasPrefix("\(option):") {
                identifiers.append(String(argument.dropFirst(option.count + 1)))
            }
        }
        return identifiers
    }

    /// The gate writes its bundles into a directory of its own. Nothing reads them once the run
    /// has been reported, in either processing mode.
    private func removeStressResultBundles(_ stressNewTests: StressNewTestsResult?) async {
        guard let directory = stressNewTests?.resultBundlePaths.first?.parentDirectory else { return }
        try? await fileSystem.remove(directory)
    }

    private func uploadResultBundleIfNeeded(
        testSummary: TestSummary?,
        resultBundlePath: AbsolutePath?,
        projectDerivedDataDirectory: AbsolutePath?,
        config: Tuist,
        quarantinedTests: [TestIdentifier] = [],
        shardPlanId: String? = nil,
        shardIndex: Int? = nil,
        scheme: String? = nil,
        mode: TestProcessingMode = .local,
        onlyTestIdentifiers: [String] = [],
        skipTestIdentifiers: [String] = [],
        stressNewTests: StressNewTestsResult? = nil,
        xcodebuildArguments: [String] = [],
        schemeTargets: [String: String] = [:]
    ) async {
        guard config.fullHandle != nil else { return }

        await captureTestRunReport(scheme: scheme, resultBundlePath: resultBundlePath)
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

    /// Captures a lightweight per-scheme test summary into `RunMetadataStorage` so the GitHub Actions
    /// job summary can be rendered locally, without waiting for the server to finish parsing the
    /// uploaded result bundle. Best-effort: any failure is ignored.
    private func captureTestRunReport(scheme: String?, resultBundlePath: AbsolutePath?) async {
        guard let scheme, let resultBundlePath,
              let statuses = try? await xcResultService.parseTestStatuses(path: resultBundlePath)
        else { return }

        await RunMetadataStorage.current.add(
            testRunReport: RunReportTestRun(scheme: scheme, testStatuses: statuses, skippedTestModules: nil)
        )
    }

    private func loadQuarantinedTests(
        config: Tuist,
        skipQuarantine: Bool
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
        do {
            let (muted, skipped) = try await (mutedTask, skippedTask)
            let total = muted.count + skipped.count
            if total > 0 {
                Logger.current.notice(
                    "Found \(total) quarantined test(s): \(muted.count) muted, \(skipped.count) skipped",
                    metadata: .subsection
                )
            }
            return (muted, skipped)
        } catch {
            AlertController.current.warning(
                .alert("Failed to fetch quarantined tests: \(error.localizedDescription). Running all tests.")
            )
            return ([], [])
        }
    }
}

extension XcodeBuildTestCommandService {
    /// Runs xcodebuild telling the test processes where to record when the run collects evidence, and
    /// reduces what it wrote, and exports the run's coverage, before anything else (a stress pass)
    /// runs tests over the same derived data and replaces the profile. The run's own outcome is
    /// what the caller sees.
    private func runCollectingCoverage(
        arguments: [String],
        resultBundlePath: AbsolutePath?,
        derivedDataPath: AbsolutePath?,
        config: Tuist
    ) async throws {
        let destination = passedValue(for: "-destination", arguments: arguments)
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
                try await xcodeBuildController.run(arguments: arguments)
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
}

extension XcodeBuildTestCommandService {
    func run(
        passthroughXcodebuildArguments: [String],
        skipQuarantine: Bool = false,
        shardIndex: Int? = nil,
        shardReference: String? = nil,
        shardPlanId: String? = nil,
        shardArchivePath: AbsolutePath? = nil,
        mode: TestProcessingMode? = nil,
        stressNewTests: StressNewTestsMode? = nil,
        // nil decides automatically (see `SnapshotsTestRunner.run`); callers that don't pass it stay off.
        snapshots: Bool? = false,
        snapshotSet: String? = nil,
        selectiveTesting: Bool = true
    ) async throws {
        let runTests = {
            try await self.runTests(
                passthroughXcodebuildArguments: passthroughXcodebuildArguments,
                skipQuarantine: skipQuarantine,
                shardIndex: shardIndex,
                shardReference: shardReference,
                shardPlanId: shardPlanId,
                shardArchivePath: shardArchivePath,
                mode: mode,
                stressNewTests: stressNewTests,
                selectiveTesting: selectiveTesting
            )
        }
        guard snapshots != false else { return try await runTests() }
        // Images a run filtered out by the caller, a shard or Tuist are skipped, not removed.
        let callerFiltered = !Self.testIdentifiers(for: "-only-testing", in: passthroughXcodebuildArguments).isEmpty
            || !Self.testIdentifiers(for: "-skip-testing", in: passthroughXcodebuildArguments).isEmpty
        try await snapshotsTestRunner.run(
            enabled: snapshots,
            set: snapshotSet ?? passedValue(for: "-scheme", arguments: passthroughXcodebuildArguments) ?? "default",
            path: try await path(passthroughXcodebuildArguments: passthroughXcodebuildArguments),
            skippedTests: {
                let tuistSkippedTests = await RunMetadataStorage.current.skippedTests
                return tuistSkippedTests || callerFiltered || shardIndex != nil
            },
            tests: { environment in
                try await XcodeBuildEnvironment.$additionalVariables.withValue(
                    XcodeBuildEnvironment.additionalVariables.merging(environment) { _, new in new }
                ) {
                    try await runTests()
                }
            }
        )
    }

    private func path(
        passthroughXcodebuildArguments: [String]
    ) async throws -> AbsolutePath {
        let currentWorkingDirectory = try await Environment.current.currentWorkingDirectory()
        if let workspaceOrProjectPath = passedValue(for: "-workspace", arguments: passthroughXcodebuildArguments) ??
            passedValue(for: "-project", arguments: passthroughXcodebuildArguments)
        {
            return try AbsolutePath(validating: workspaceOrProjectPath, relativeTo: currentWorkingDirectory)
        } else {
            return currentWorkingDirectory
        }
    }

    private func rootDirectory() async -> AbsolutePath? {
        guard let workingDirectory = try? await Environment.current.currentWorkingDirectory() else {
            return nil
        }
        return try? await rootDirectoryLocator.locate(from: workingDirectory)
    }
}
