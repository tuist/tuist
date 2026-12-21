import FileSystem
import Foundation
import Logging
import Mockable
import Path
import Testing
import TuistAlert
import TuistAutomation
import TuistConfig
import TuistConfigLoader
import TuistCore
import TuistEnvironment
import TuistEnvironmentTesting
import TuistGit
import TuistLoader
import TuistRootDirectoryLocator
import TuistServer
import TuistSupport
import TuistTesting
import TuistUniqueIDGenerator
import TuistXCActivityLog
import TuistXcodeBuildProducts
import TuistXCResultService
import XcodeGraph
import protocol XcodeGraphMapper.XcodeGraphMapping
import XCResultParser

import TestCoverageAttribution
@testable import TuistKit

@Suite(.coverageAttribution)
struct XcodeBuildTestCommandServiceTests {
    private let fileSystem = FileSystem()
    private let xcodeBuildController = MockXcodeBuildControlling()
    private let configLoader = MockConfigLoading()
    private let cacheDirectoriesProvider = MockCacheDirectoriesProviding()
    private let uniqueIDGenerator = MockUniqueIDGenerating()
    private let xcodeBuildArgumentParser = MockXcodeBuildArgumentParsing()
    private let derivedDataLocator = MockDerivedDataLocating()
    private let xcActivityLogController = MockXCActivityLogControlling()
    private let uploadResultBundleService = MockUploadResultBundleServicing()
    private let xcResultService = MockXCResultServicing()
    private let rootDirectoryLocator = MockRootDirectoryLocating()
    private let testQuarantineService = MockTestQuarantineServicing()
    private let testCaseListService = MockTestCaseListServicing()
    private let shardService = MockShardServicing()
    private let serverEnvironmentService = MockServerEnvironmentServicing()
    private let uploadBuildRunService = MockUploadBuildRunServicing()
    private let subject: XcodeBuildTestCommandService

    init() {
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .any)
            .willReturn([])
        given(testQuarantineService)
            .markQuarantinedTests(testSummary: .any, quarantinedTests: .any)
            .willProduce { summary, _ in summary }
        given(testQuarantineService)
            .onlyQuarantinedTestsFailed(testSummary: .any)
            .willReturn(false)
        given(serverEnvironmentService)
            .url(configServerURL: .any)
            .willReturn(URL(string: "https://tuist.dev")!)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(nil)
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(rootDirectoryLocator)
            .locate(from: .any)
            .willReturn(nil)
        given(uploadBuildRunService)
            .uploadBuildRun(activityLogPath: .any, projectPath: .any, config: .any, scheme: .any, configuration: .any)
            .willReturn(URL(string: "https://tuist.dev/test")!)

        subject = XcodeBuildTestCommandService(
            fileSystem: fileSystem,
            xcodeBuildController: xcodeBuildController,
            configLoader: configLoader,
            cacheDirectoriesProvider: cacheDirectoriesProvider,
            uniqueIDGenerator: uniqueIDGenerator,
            xcodeBuildArgumentParser: xcodeBuildArgumentParser,
            derivedDataLocator: derivedDataLocator,
            xcActivityLogController: xcActivityLogController,
            uploadResultBundleService: uploadResultBundleService,
            xcResultService: xcResultService,
            rootDirectoryLocator: rootDirectoryLocator,
            testQuarantineService: testQuarantineService,
            testCaseListService: testCaseListService,
            shardService: shardService,
            serverEnvironmentService: serverEnvironmentService,
            uploadBuildRunService: uploadBuildRunService
        )
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func runsXcodeBuildWithPassthroughArguments() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        // Given
        let arguments = ["test", "-scheme", "MyAppTests"]
        let uniqueID = "unique-id-123"
        let derivedDataPath = temporaryDirectory.appending(component: "DerivedData")
        let activityLogPath = derivedDataPath.appending(components: "Logs", "Build", "activity.xcactivitylog")
        let activityLogFile: XCActivityLogFile = .test(path: activityLogPath)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test())

        given(cacheDirectoriesProvider)
            .cacheDirectory(for: .value(.runs))
            .willReturn(temporaryDirectory.appending(component: "cache"))

        given(uniqueIDGenerator)
            .uniqueID()
            .willReturn(uniqueID)

        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(
                .test(
                    derivedDataPath: derivedDataPath
                )
            )

        given(xcActivityLogController)
            .mostRecentActivityLogFile(projectDerivedDataDirectory: .value(derivedDataPath), filter: .any)
            .willReturn(activityLogFile)

        given(xcodeBuildController)
            .run(arguments: .any)
            .willReturn()

        // When
        try await subject.run(passthroughXcodebuildArguments: arguments)

        // Then
        let expectedResultBundlePath = temporaryDirectory.appending(components: "cache", "\(uniqueID).xcresult")
        verify(xcodeBuildController)
            .run(arguments: .value([
                "test",
                "-scheme", "MyAppTests",
                "-resultBundlePath", expectedResultBundlePath.pathString,
            ]))
            .called(1)

        await #expect(RunMetadataStorage.current.buildRunId == activityLogPath.basenameWithoutExt)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment(), .withMockedDependencies(), arguments: [true, false])
    func bumpsCoverageCountersAtomicallyWhenCoverageIsUploaded(uploadsCoverage: Bool) async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = uploadsCoverage ? "1" : "0"
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test())
        given(cacheDirectoriesProvider)
            .cacheDirectory(for: .value(.runs))
            .willReturn(temporaryDirectory.appending(component: "cache"))
        given(uniqueIDGenerator)
            .uniqueID()
            .willReturn("unique-id")
        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(.test(derivedDataPath: temporaryDirectory.appending(component: "DerivedData")))
        given(xcActivityLogController)
            .mostRecentActivityLogFile(projectDerivedDataDirectory: .any, filter: .any)
            .willReturn(nil)
        given(xcodeBuildController)
            .run(arguments: .any)
            .willReturn()

        try await subject.run(passthroughXcodebuildArguments: ["test", "-scheme", "MyAppTests"])

        let resultBundlePath = temporaryDirectory.appending(components: "cache", "unique-id.xcresult").pathString
        let arguments = ["test", "-scheme", "MyAppTests", "-resultBundlePath", resultBundlePath]
        verify(xcodeBuildController)
            .run(arguments: .value(uploadsCoverage ? AtomicCoverageCounters.adding(to: arguments) : arguments))
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func preservesResultBundlePathWhenPassed() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        // Given
        let resultBundlePath = temporaryDirectory.appending(component: "custom.xcresult")
        let arguments = ["test", "-scheme", "MyAppTests", "-resultBundlePath", resultBundlePath.pathString]
        let derivedDataPath = temporaryDirectory.appending(component: "DerivedData")
        let activityLogPath = derivedDataPath.appending(components: "Logs", "Build", "activity.xcactivitylog")
        let activityLogFile: XCActivityLogFile = .test(path: activityLogPath)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test())

        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(
                .test(
                    derivedDataPath: derivedDataPath
                )
            )

        given(xcActivityLogController)
            .mostRecentActivityLogFile(projectDerivedDataDirectory: .value(derivedDataPath), filter: .any)
            .willReturn(activityLogFile)

        given(xcodeBuildController)
            .run(arguments: .any)
            .willReturn()

        // When
        try await subject.run(passthroughXcodebuildArguments: arguments)

        // Then — the user-supplied `-resultBundlePath` arg is forwarded verbatim to
        // xcodebuild. `RunMetadataStorage.resultBundlePath` is intentionally left `nil`
        // for test flows: both local (test summary) and remote (uploadResultBundle)
        // own the bundle handoff without relying on `UploadAnalyticsService`.
        verify(xcodeBuildController)
            .run(
                arguments: .value([
                    "test",
                    "-scheme", "MyAppTests",
                    "-resultBundlePath", resultBundlePath.pathString,
                ])
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func logsWarningWhenInspectResultBundleFails() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let alertController = AlertController()
        try await AlertController.$current.withValue(alertController) {
            // Given
            let resultBundlePath = temporaryDirectory.appending(component: "test.xcresult")
            try await fileSystem.makeDirectory(at: resultBundlePath)
            let arguments = ["test", "-scheme", "MyAppTests", "-resultBundlePath", resultBundlePath.pathString]
            let derivedDataPath = temporaryDirectory.appending(component: "DerivedData")
            let activityLogPath = derivedDataPath.appending(components: "Logs", "Build", "activity.xcactivitylog")
            let activityLogFile: XCActivityLogFile = .test(path: activityLogPath)

            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.test(fullHandle: "tuist/tuist", url: URL(string: "https://example.com")!))

            xcResultService.reset()
            given(xcResultService)
                .coveredFilePaths(path: .any)
                .willReturn(nil)
            given(xcResultService)
                .parse(path: .any, rootDirectory: .any)
                .willReturn(TestSummary(testPlanName: nil, status: .passed, duration: 0, testModules: []))
            given(xcResultService)
                .parseTestStatuses(path: .any)
                .willReturn(TestResultStatuses(testCases: []))

            given(xcodeBuildArgumentParser)
                .parse(.any)
                .willReturn(
                    .test(
                        derivedDataPath: derivedDataPath
                    )
                )

            given(xcActivityLogController)
                .mostRecentActivityLogFile(projectDerivedDataDirectory: .value(derivedDataPath), filter: .any)
                .willReturn(activityLogFile)

            given(xcodeBuildController)
                .run(arguments: .any)
                .willReturn()

            given(uploadResultBundleService)
                .uploadTestSummary(
                    testSummary: .any,
                    resultBundlePath: .any,
                    projectDerivedDataDirectory: .any,
                    config: .any,
                    shardPlanId: .any,
                    shardIndex: .any,
                    onlyTestIdentifiers: .any,
                    skipTestIdentifiers: .any,
                    stressNewTests: .any
                )
                .willThrow(TestError("Inspect failed"))

            // When
            try await subject.run(passthroughXcodebuildArguments: arguments)

            // Then
            verify(uploadResultBundleService)
                .uploadTestSummary(
                    testSummary: .any,
                    resultBundlePath: .any,
                    projectDerivedDataDirectory: .any,
                    config: .any,
                    shardPlanId: .any,
                    shardIndex: .any,
                    onlyTestIdentifiers: .any,
                    skipTestIdentifiers: .any,
                    stressNewTests: .any
                )
                .called(1)
            let warnings = alertController.warnings()
            #expect(warnings.count == 1)
            #expect(warnings.first?.message.plain().contains("Failed to upload test results") == true)
        }
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func recordsTheTestsTheCallerLimitedTheRunTo() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        // Given
        let resultBundlePath = temporaryDirectory.appending(component: "test.xcresult")
        try await fileSystem.makeDirectory(at: resultBundlePath)
        let arguments = [
            "test",
            "-scheme", "MyAppTests",
            "-resultBundlePath", resultBundlePath.pathString,
            "-only-testing", "AppTests/SmokeSuite",
        ]
        let derivedDataPath = temporaryDirectory.appending(component: "DerivedData")
        let activityLogPath = derivedDataPath.appending(components: "Logs", "Build", "activity.xcactivitylog")
        let activityLogFile: XCActivityLogFile = .test(path: activityLogPath)

        // A non-Tuist server URL keeps the run on the local processing mode, where the summary is
        // uploaded from here rather than from the result bundle.
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist", url: URL(string: "https://example.com")!))

        xcResultService.reset()
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(TestSummary(testPlanName: nil, status: .passed, duration: 0, testModules: []))
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))

        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(.test(derivedDataPath: derivedDataPath))

        given(xcActivityLogController)
            .mostRecentActivityLogFile(projectDerivedDataDirectory: .value(derivedDataPath), filter: .any)
            .willReturn(activityLogFile)

        given(xcodeBuildController)
            .run(arguments: .any)
            .willReturn()

        given(uploadResultBundleService)
            .uploadTestSummary(
                testSummary: .any,
                resultBundlePath: .any,
                projectDerivedDataDirectory: .any,
                config: .any,
                shardPlanId: .any,
                shardIndex: .any,
                onlyTestIdentifiers: .any,
                skipTestIdentifiers: .any,
                stressNewTests: .any
            )
            .willReturn(
                Components.Schemas.RunsTest(
                    duration: 0,
                    id: "test-id",
                    project_id: 1,
                    test_case_runs: [],
                    _type: .test,
                    url: "https://tuist.dev/tuist/tuist/runs/test-id"
                )
            )

        // When
        try await subject.run(passthroughXcodebuildArguments: arguments)

        // Then: a run the caller narrowed says nothing about what its modules hold, and the server
        // needs to know what it was limited to before reading its suites back as an inventory.
        verify(uploadResultBundleService)
            .uploadTestSummary(
                testSummary: .any,
                resultBundlePath: .any,
                projectDerivedDataDirectory: .any,
                config: .any,
                shardPlanId: .any,
                shardIndex: .any,
                onlyTestIdentifiers: .value(["AppTests/SmokeSuite"]),
                skipTestIdentifiers: .any,
                stressNewTests: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func skipsResultBundleUploadWhenInspectModeIsOff() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        // Given
        let resultBundlePath = temporaryDirectory.appending(component: "test.xcresult")
        try await fileSystem.makeDirectory(at: resultBundlePath)
        let arguments = ["test", "-scheme", "MyAppTests", "-resultBundlePath", resultBundlePath.pathString]
        let derivedDataPath = temporaryDirectory.appending(component: "DerivedData")
        let activityLogPath = derivedDataPath.appending(components: "Logs", "Build", "activity.xcactivitylog")
        let activityLogFile: XCActivityLogFile = .test(path: activityLogPath)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist", url: URL(string: "https://tuist.dev")!))

        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(.test(derivedDataPath: derivedDataPath))

        given(xcActivityLogController)
            .mostRecentActivityLogFile(projectDerivedDataDirectory: .value(derivedDataPath), filter: .any)
            .willReturn(activityLogFile)

        given(xcodeBuildController)
            .run(arguments: .any)
            .willReturn()

        // When
        try await subject.run(
            passthroughXcodebuildArguments: arguments,
            mode: .off
        )

        // Then
        verify(uploadResultBundleService)
            .uploadResultBundle(
                resultBundlePath: .any,
                config: .any,
                quarantinedTests: .any,
                buildRunId: .any,
                shardPlanId: .any,
                shardIndex: .any,
                onlyTestIdentifiers: .any,
                skipTestIdentifiers: .any,
                stressNewTests: .any,
                stressResultBundlePaths: .any,
                scheme: .any
            )
            .called(0)
        verify(uploadResultBundleService)
            .uploadTestSummary(
                testSummary: .any,
                resultBundlePath: .any,
                projectDerivedDataDirectory: .any,
                config: .any,
                shardPlanId: .any,
                shardIndex: .any,
                onlyTestIdentifiers: .any,
                skipTestIdentifiers: .any,
                stressNewTests: .any
            )
            .called(0)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func uploadsBuildRunWhenFullHandleConfigured() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        // Given
        let arguments = ["test", "-scheme", "MyAppTests"]
        let derivedDataPath = temporaryDirectory.appending(component: "DerivedData")
        let activityLogPath = derivedDataPath.appending(components: "Logs", "Build", "activity.xcactivitylog")
        let activityLogFile: XCActivityLogFile = .test(path: activityLogPath)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist", url: URL(string: "https://example.com")!))

        given(cacheDirectoriesProvider)
            .cacheDirectory(for: .value(.runs))
            .willReturn(temporaryDirectory.appending(component: "cache"))

        given(uniqueIDGenerator)
            .uniqueID()
            .willReturn("unique-id-123")

        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(.test(derivedDataPath: derivedDataPath))

        given(xcActivityLogController)
            .mostRecentActivityLogFile(projectDerivedDataDirectory: .value(derivedDataPath), filter: .any)
            .willReturn(activityLogFile)

        given(xcodeBuildController)
            .run(arguments: .any)
            .willReturn()

        // When
        try await subject.run(passthroughXcodebuildArguments: arguments)

        // Then
        verify(uploadBuildRunService)
            .uploadBuildRun(
                activityLogPath: .value(activityLogPath),
                projectPath: .any,
                config: .any,
                scheme: .value("MyAppTests"),
                configuration: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func doesNotUploadBuildRunWhenNoFullHandle() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        // Given
        let arguments = ["test", "-scheme", "MyAppTests"]
        let derivedDataPath = temporaryDirectory.appending(component: "DerivedData")
        let activityLogPath = derivedDataPath.appending(components: "Logs", "Build", "activity.xcactivitylog")
        let activityLogFile: XCActivityLogFile = .test(path: activityLogPath)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: nil))

        given(cacheDirectoriesProvider)
            .cacheDirectory(for: .value(.runs))
            .willReturn(temporaryDirectory.appending(component: "cache"))

        given(uniqueIDGenerator)
            .uniqueID()
            .willReturn("unique-id-123")

        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(.test(derivedDataPath: derivedDataPath))

        given(xcActivityLogController)
            .mostRecentActivityLogFile(projectDerivedDataDirectory: .value(derivedDataPath), filter: .any)
            .willReturn(activityLogFile)

        given(xcodeBuildController)
            .run(arguments: .any)
            .willReturn()

        // When
        try await subject.run(passthroughXcodebuildArguments: arguments)

        // Then
        verify(uploadBuildRunService)
            .uploadBuildRun(activityLogPath: .any, projectPath: .any, config: .any, scheme: .any, configuration: .any)
            .called(0)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func passesShardArchivePathToShardService() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let shardArchivePath = temporaryDirectory.appending(component: "bundle.aar")
        let testProductsPath = temporaryDirectory.appending(component: "Extracted.xctestproducts")
        let resultBundlePath = temporaryDirectory.appending(component: "test.xcresult")

        try await fileSystem.makeDirectory(at: testProductsPath)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist", url: URL(string: "https://example.com")!))

        given(serverEnvironmentService)
            .url(configServerURL: .any)
            .willReturn(URL(string: "https://tuist.dev")!)

        given(shardService)
            .shard(
                shardIndex: .any,
                fullHandle: .any,
                serverURL: .any,
                reference: .any,
                shardPlanId: .any,
                testProductsPath: .any,
                testProductsArchivePath: .any
            )
            .willReturn(
                Shard(
                    reference: "ref",
                    shardPlanId: "plan-123",
                    testProductsPath: testProductsPath,
                    testIdentifiers: ["AppTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppTests"],
                    selectiveTestingGraph: nil
                )
            )

        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(.test())

        given(xcodeBuildController)
            .run(arguments: .any)
            .willReturn()

        try await subject.run(
            passthroughXcodebuildArguments: [
                "test",
                "-scheme", "MyAppTests",
                "-resultBundlePath", resultBundlePath.pathString,
            ],
            shardIndex: 1,
            shardPlanId: "plan-123",
            shardArchivePath: shardArchivePath
        )

        verify(shardService)
            .shard(
                shardIndex: .value(1),
                fullHandle: .value("tuist/tuist"),
                serverURL: .any,
                reference: .any,
                shardPlanId: .value("plan-123"),
                testProductsPath: .value(nil),
                testProductsArchivePath: .value(shardArchivePath)
            )
            .called(1)
    }

    /// A subject whose coverage-based test selection, over the `App` scheme of `App.xcodeproj` in
    /// `directory` (`CoreTests` and `UITests`), skips `skippedTests`.
    private func coverageSelectingSubject(
        directory temporaryDirectory: AbsolutePath,
        skippedTests: [SkippedTest],
        outcome: TestImpactRunOutcome? = nil,
        coverage: Tuist.TestInsights.Coverage = .init()
    ) -> (subject: XcodeBuildTestCommandService, createRunService: MockCreateTestImpactRunServicing, projectPath: AbsolutePath) {
        Environment.mocked?.variables["TUIST_TEST_SELECTIVE_TESTING_LOCAL"] = "1"
        let projectPath = temporaryDirectory.appending(component: "App.xcodeproj")
        let reference = { TargetReference(projectPath: temporaryDirectory, name: $0) }
        // `OtherTests` isn't in the scheme, so the selection doesn't ask about it.
        let graph = Graph.test(projects: [temporaryDirectory: .test(
            path: temporaryDirectory,
            targets: [
                .test(name: "App", product: .app),
                .test(name: "CoreTests", product: .unitTests),
                .test(name: "UITests", product: .uiTests),
                .test(name: "OtherTests", product: .unitTests),
            ],
            schemes: [.test(name: "App", testAction: .test(targets: [
                .test(target: reference("CoreTests")),
                .test(target: reference("UITests")),
            ]))]
        )])
        let xcodeGraphMapper = MockXcodeGraphMapping()
        given(xcodeGraphMapper).map(at: .value(projectPath)).willReturn(graph)
        let gitController = MockGitControlling()
        given(gitController).isInGitRepository(workingDirectory: .any).willReturn(true)
        given(gitController).topLevelGitDirectory(workingDirectory: .any).willReturn(temporaryDirectory)
        given(gitController).gitInfo(workingDirectory: .any).willReturn(.test(branch: "feature", sha: "head"))
        given(gitController).checkedOutCommit(workingDirectory: .any)
            .willReturn(GitCheckedOutCommit(sha: "head", parentSHAs: ["parent"]))
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        let gitHistoryService = MockGitHistoryServicing()
        given(gitHistoryService)
            .sync(gitInfo: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any, coverage: .any)
            .willReturn(nil)
        given(gitHistoryService)
            .storeCommitFiles(
                sha: .any, parentSHAs: .any, repositoryURL: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any
            )
            .willReturn(.stored)
        let createRunService = MockCreateTestImpactRunServicing()
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(outcome ?? .selected(TestImpactSelection(
                runID: "run",
                requested: 3,
                selected: 3 - skippedTests.count,
                skipped: skippedTests.count,
                skippedTests: skippedTests
            )))
        let resolveBaselineService = MockResolveTestImpactBaselineServicing()
        let subject = XcodeBuildTestCommandService(
            fileSystem: fileSystem,
            xcodeBuildController: xcodeBuildController,
            configLoader: configLoader,
            cacheDirectoriesProvider: cacheDirectoriesProvider,
            uniqueIDGenerator: uniqueIDGenerator,
            xcodeBuildArgumentParser: xcodeBuildArgumentParser,
            derivedDataLocator: derivedDataLocator,
            xcActivityLogController: xcActivityLogController,
            uploadResultBundleService: uploadResultBundleService,
            xcResultService: xcResultService,
            rootDirectoryLocator: rootDirectoryLocator,
            testQuarantineService: testQuarantineService,
            testCaseListService: testCaseListService,
            shardService: shardService,
            serverEnvironmentService: serverEnvironmentService,
            uploadBuildRunService: uploadBuildRunService,
            testImpact: XcodeBuildTestImpact(
                xcodeGraphMapper: xcodeGraphMapper,
                serverEnvironmentService: serverEnvironmentService,
                makeSelector: {
                    TestImpactSelector(
                        invocation: $0,
                        gitController: gitController,
                        resolveBaselineService: resolveBaselineService,
                        createRunService: createRunService,
                        gitHistoryService: gitHistoryService,
                        reportsWithoutCredentials: { _ in false }
                    )
                }
            )
        )
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(
                fullHandle: "acme/app",
                testInsights: .init(coverage: coverage, selectiveTesting: .init(strategy: .coverage))
            ))
        given(cacheDirectoriesProvider)
            .cacheDirectory(for: .value(.runs))
            .willReturn(temporaryDirectory.appending(component: "cache"))
        given(uniqueIDGenerator).uniqueID().willReturn("unique-id")
        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(.test(derivedDataPath: temporaryDirectory.appending(component: "DerivedData")))
        given(xcActivityLogController)
            .mostRecentActivityLogFile(projectDerivedDataDirectory: .any, filter: .any)
            .willReturn(nil)
        return (subject, createRunService, projectPath)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment(), .withMockedDependencies())
    func appliesCoverageBasedTestSelectionToXcodebuild() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let (subject, createRunService, projectPath) = coverageSelectingSubject(
            directory: temporaryDirectory,
            skippedTests: [
                SkippedTest(module: "UITests", suite: nil, name: nil),
                SkippedTest(module: "CoreTests", suite: "MoneyTests", name: "testAdd()"),
            ]
        )
        let argumentsDuringRun = LockedValue<[String]>([])
        let skipFileDuringRun = LockedValue<String?>(nil)
        given(xcodeBuildController)
            .run(arguments: .any)
            .willProduce { arguments in
                argumentsDuringRun.mutate { $0 = arguments }
                if let path = XcodeBuildEnvironment.additionalVariables[TestImpactSkipList.skipFileEnvironmentVariable] {
                    let contents = try String(contentsOfFile: path, encoding: .utf8)
                    skipFileDuringRun.mutate { $0 = contents }
                }
            }

        try await subject.run(
            passthroughXcodebuildArguments: ["test", "-project", projectPath.pathString, "-scheme", "App"],
            mode: .off
        )

        verify(createRunService).createTestImpactRun(
            fullHandle: .value("acme/app"),
            serverURL: .any,
            request: .matching { $0.modules == ["CoreTests", "UITests"] && $0.scheme == "App" }
        ).called(1)
        let arguments = argumentsDuringRun.value
        let skipped = zip(arguments, arguments.dropFirst()).filter { $0.0 == "-skip-testing" }.map(\.1)
        #expect(skipped == ["UITests"])
        #expect(skipFileDuringRun.value == "CoreTests/MoneyTests/testAdd()\n")
    }

    /// The branch rules' coverage scope decides whether the run records what each test executed,
    /// unless the run set one itself.
    @Test(
        .inTemporaryDirectory,
        .withMockedEnvironment(),
        .withMockedDependencies(),
        arguments: [
            ("run", false, false),
            ("test", false, true),
            ("run", true, true),
        ]
    )
    func recordsEvidenceAtTheScopeTheBranchRulesChose(
        answeredScope: String,
        explicitScope: Bool,
        records: Bool
    ) async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let (subject, _, projectPath) = coverageSelectingSubject(
            directory: temporaryDirectory,
            skippedTests: [],
            outcome: .fallback(
                runID: "run",
                reason: .runPolicyAllTests,
                matchedPath: nil,
                coverageScope: answeredScope
            ),
            coverage: .init(upload: true, scope: .test, scopeIsExplicit: explicitScope)
        )
        let attributionDirectoryDuringRun = LockedValue<String?>(nil)
        given(xcodeBuildController)
            .run(arguments: .any)
            .willProduce { _ in
                attributionDirectoryDuringRun.mutate {
                    $0 = XcodeBuildEnvironment.additionalVariables["TEST_RUNNER_TEST_COVERAGE_ATTRIBUTION_DIR"]
                }
            }

        try await subject.run(
            passthroughXcodebuildArguments: [
                "test", "-project", projectPath.pathString, "-scheme", "App", "-destination", "platform=macOS",
            ],
            mode: .off
        )

        #expect((attributionDirectoryDuringRun.value != nil) == records)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment(), .withMockedDependencies())
    func finishesEarlyWhenCoverageBasedTestSelectionSkipsEveryTestTarget() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let (subject, _, projectPath) = coverageSelectingSubject(
            directory: temporaryDirectory,
            skippedTests: [
                SkippedTest(module: "CoreTests", suite: nil, name: nil),
                SkippedTest(module: "UITests", suite: nil, name: nil),
            ]
        )
        given(xcodeBuildController).run(arguments: .any).willReturn()
        given(uploadResultBundleService)
            .uploadTestSummary(
                testSummary: .any,
                resultBundlePath: .any,
                projectDerivedDataDirectory: .any,
                config: .any,
                shardPlanId: .any,
                shardIndex: .any,
                onlyTestIdentifiers: .any,
                skipTestIdentifiers: .any,
                stressNewTests: .any
            )
            .willReturn(Components.Schemas.RunsTest(
                duration: 0,
                id: "test-id",
                project_id: 1,
                test_case_runs: [],
                _type: .test,
                url: "https://tuist.dev/acme/app/runs/test-id"
            ))

        // xcodebuild fails ("There are no test bundles available to test") when every bundle is skipped.
        try await subject.run(
            passthroughXcodebuildArguments: ["test", "-project", projectPath.pathString, "-scheme", "App"],
            mode: .local
        )

        verify(xcodeBuildController).run(arguments: .any).called(0)
        verify(uploadResultBundleService)
            .uploadTestSummary(
                testSummary: .matching { $0.testModules.isEmpty && $0.status == .passed && $0.testPlanName == "App" },
                resultBundlePath: .value(nil),
                projectDerivedDataDirectory: .any,
                config: .any,
                shardPlanId: .any,
                shardIndex: .any,
                onlyTestIdentifiers: .any,
                skipTestIdentifiers: .any,
                stressNewTests: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment(), .withMockedDependencies())
    func scopesCoverageBasedTestSelectionToTheTestPlanAndTheCallersSelection() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let reference = { TargetReference(projectPath: temporaryDirectory, name: $0) }
        let plan = { (name: String, isDefault: Bool, targets: [String]) in
            TestPlan(
                path: temporaryDirectory.appending(component: "\(name).xctestplan"),
                testTargets: targets.map { TestableTarget.test(target: reference($0)) },
                isDefault: isDefault
            )
        }
        let graph = Graph.test(projects: [temporaryDirectory: .test(
            path: temporaryDirectory,
            targets: ["CoreTests", "CatalogTests", "UITests"].map { Target.test(name: $0, product: .unitTests) },
            schemes: [.test(name: "App", testAction: .test(
                targets: [.test(target: reference("CoreTests"))],
                testPlans: [
                    plan("Unit", true, ["CoreTests", "CatalogTests"]),
                    plan("All", false, ["CoreTests", "CatalogTests", "UITests"]),
                ]
            ))]
        )])
        let names = { (testPlan: String?, only: [String], skip: [String]) in
            XcodeBuildTestImpact.testTargets(
                graph: graph,
                scheme: "App",
                testPlan: testPlan,
                onlyTesting: only,
                skipTesting: skip
            )
            .map(\.name)
        }

        // The scheme's default plan wins over its testables, and `-testPlan` picks another.
        #expect(names(nil, [], []) == ["CoreTests", "CatalogTests"])
        #expect(names("All", [], []) == ["CoreTests", "CatalogTests", "UITests"])
        // `-only-testing` keeps the modules it names, down to single tests; `-skip-testing` drops whole modules only.
        #expect(names("All", ["UITests/LoginTests/testLogin()"], []) == ["UITests"])
        #expect(names("All", [], ["CatalogTests", "CoreTests/MoneyTests"]) == ["CoreTests", "UITests"])
    }
}

@Mockable
protocol XcodeGraphMapping: XcodeGraphMapper.XcodeGraphMapping {
    func map(at path: AbsolutePath) async throws -> Graph
}

private final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ storage: Value) {
        self.storage = storage
    }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func mutate(_ transform: (inout Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        transform(&storage)
    }
}
