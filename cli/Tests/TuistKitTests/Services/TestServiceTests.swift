import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import TestCoverageAttribution
import Testing
import struct TSCUtility.Version
import TuistAlert
import TuistAutomation
import TuistCache
import TuistCI
import TuistConfig
import TuistConfigLoader
import TuistConstants
import TuistEnvironment
import TuistEnvironmentTesting
import TuistExtension
import TuistGenerator
import TuistGit
import TuistLoader
import TuistLoggerTesting
import TuistLogging
import TuistProcess
import TuistRootDirectoryLocator
import TuistServer
import TuistSupport
import TuistXCActivityLog
import TuistXcodeBuildProducts
import TuistXCResultService
import XcodeGraph
import XCResultParser
import XCTest
@testable import TuistCore
@testable import TuistKit
@testable import TuistTesting

final class TestServiceTests: TuistUnitTestCase {
    private var subject: TestService!
    private var generator: MockGenerating!
    private var generatorFactory: MockGeneratorFactorying!
    private var xcodebuildController: MockXcodeBuildControlling!
    private var buildGraphInspector: MockBuildGraphInspecting!
    private var simulatorController: MockSimulatorControlling!
    private var contentHasher: MockContentHashing!
    private var testsCacheTemporaryDirectory: TemporaryDirectory!
    private var cacheDirectoriesProvider: MockCacheDirectoriesProviding!
    private var configLoader: MockConfigLoading!
    private var cacheStorageFactory: MockCacheStorageFactorying!
    private var cacheStorage: MockCacheStoring!
    private var runMetadataStorage: RunMetadataStorage!
    private var testedSchemes: [String] = []
    private var xcResultService: MockXCResultServicing!
    private var xcResultToolController: MockXCResultToolControlling!
    private var xcodeBuildArgumentParser: MockXcodeBuildArgumentParsing!
    private var uploadResultBundleService: MockUploadResultBundleServicing!
    private var derivedDataLocator: MockDerivedDataLocating!
    private var createTestService: MockCreateTestServicing!
    private var gitController: MockGitControlling!
    private var ciController: MockCIControlling!
    private var testQuarantineService: MockTestQuarantineServicing!
    private var testCaseListService: MockTestCaseListServicing!
    private var serverEnvironmentService: MockServerEnvironmentServicing!
    private var shardPlanService: MockShardPlanServicing!
    private var shardMatrixOutputService: MockShardMatrixOutputServicing!
    private var shardService: MockShardServicing!
    private var xcActivityLogController: MockXCActivityLogControlling!
    private var uploadBuildRunService: MockUploadBuildRunServicing!
    private var resolveTestImpactBaselineService: MockResolveTestImpactBaselineServicing!
    private var createTestImpactRunService: MockCreateTestImpactRunServicing!
    private var gitHistoryService: MockGitHistoryServicing!

    override func setUpWithError() throws {
        try super.setUpWithError()
        generator = .init()
        xcodebuildController = .init()
        buildGraphInspector = .init()
        simulatorController = .init()
        contentHasher = .init()
        testsCacheTemporaryDirectory = try TemporaryDirectory(removeTreeOnDeinit: true)
        generatorFactory = .init()
        cacheStorage = .init()
        runMetadataStorage = RunMetadataStorage()
        xcResultService = .init()
        xcResultToolController = .init()
        xcodeBuildArgumentParser = MockXcodeBuildArgumentParsing()
        uploadResultBundleService = .init()
        derivedDataLocator = .init()
        createTestService = .init()
        gitController = .init()
        ciController = .init()
        testQuarantineService = .init()
        testCaseListService = .init()
        serverEnvironmentService = .init()
        shardPlanService = .init()
        shardMatrixOutputService = .init()
        shardService = .init()
        xcActivityLogController = .init()
        uploadBuildRunService = .init()
        resolveTestImpactBaselineService = .init()
        createTestImpactRunService = .init()
        gitHistoryService = .init()
        given(gitHistoryService)
            .sync(gitInfo: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any, coverage: .any)
            .willReturn(nil)
        given(gitHistoryService)
            .uploadFiles(.any, workingDirectory: .any, fullHandle: .any, serverURL: .any, coverage: .any)
            .willReturn()
        // A server without commit files: selection diffs from the baseline as the tests stub it.
        given(gitHistoryService)
            .storeCommitFiles(
                sha: .any, parentSHAs: .any, repositoryURL: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any
            )
            .willReturn(.unsupported)
        given(xcActivityLogController)
            .mostRecentActivityLogFile(projectDerivedDataDirectory: .any, filter: .any)
            .willReturn(nil)

        cacheStorageFactory = MockCacheStorageFactorying()
        given(cacheStorageFactory)
            .cacheStorage(config: .any)
            .willReturn(cacheStorage)

        given(cacheStorage)
            .store(.any, cacheCategory: .any)
            .willReturn([])

        cacheDirectoriesProvider = MockCacheDirectoriesProviding()

        let runsCacheDirectory = try temporaryPath()
        given(cacheDirectoriesProvider)
            .cacheDirectory(for: .value(.runs))
            .willReturn(runsCacheDirectory)

        configLoader = .init()

        given(contentHasher)
            .hash(Parameter<String>.any)
            .willReturn("hash")

        given(buildGraphInspector)
            .buildArguments(project: .any, target: .any, configuration: .any, skipSigning: .any)
            .willReturn([])

        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(
                .test(destination: nil)
            )

        given(derivedDataLocator)
            .locate(for: .any)
            .willReturn(try temporaryPath().appending(component: "DerivedData"))

        given(gitController)
            .isInGitRepository(workingDirectory: .any)
            .willReturn(true)

        given(gitController)
            .topLevelGitDirectory(workingDirectory: .any)
            .willReturn(try temporaryPath())

        given(gitController)
            .gitInfo(workingDirectory: .any)
            .willReturn(.test())

        given(ciController)
            .ciInfo()
            .willReturn(nil)

        given(serverEnvironmentService)
            .url(configServerURL: .any)
            .willReturn(URL(string: "https://tuist.dev")!)

        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .any)
            .willReturn([])
        given(testQuarantineService)
            .markQuarantinedTests(testSummary: .any, quarantinedTests: .any)
            .willProduce { summary, _ in summary }
        given(testQuarantineService)
            .onlyQuarantinedTestsFailed(testSummary: .any)
            .willReturn(false)
        given(testQuarantineService)
            .onlyQuarantinedTestsFailed(testStatuses: .any, quarantinedTests: .any)
            .willReturn(false)
        given(shardMatrixOutputService)
            .output(.any)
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
                    id: "stub",
                    project_id: 0,
                    test_case_runs: [],
                    _type: .test,
                    url: ""
                )
            )

        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(nil)
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)

        subject = TestService(
            generatorFactory: generatorFactory,
            cacheStorageFactory: cacheStorageFactory,
            xcodebuildController: xcodebuildController,
            buildGraphInspector: buildGraphInspector,
            simulatorController: simulatorController,
            cacheDirectoriesProvider: cacheDirectoriesProvider,
            configLoader: configLoader,
            xcResultService: xcResultService,
            xcResultToolController: xcResultToolController,
            gitController: gitController,
            uploadResultBundleService: uploadResultBundleService,
            derivedDataLocator: derivedDataLocator,
            createTestService: createTestService,
            gitHistoryService: gitHistoryService,
            serverEnvironmentService: serverEnvironmentService,
            ciController: ciController,
            testQuarantineService: testQuarantineService,
            testCaseListService: testCaseListService,
            shardPlanService: shardPlanService,
            shardMatrixOutputService: shardMatrixOutputService,
            shardService: shardService,
            xcActivityLogController: xcActivityLogController,
            uploadBuildRunService: uploadBuildRunService,
            resolveTestImpactBaselineService: resolveTestImpactBaselineService,
            createTestImpactRunService: createTestImpactRunService
        )

        given(simulatorController)
            .findAvailableDevice(
                platform: .any,
                version: .any,
                minVersion: .any,
                deviceName: .any
            )
            .willReturn(.test())

        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])

        given(buildGraphInspector)
            .testableTarget(
                scheme: .any, testPlan: .any, testTargets: .any, skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(.test())

        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willProduce { _, scheme, _, _, _, _, _, _, _, _, _, _, _, _ in
                self.testedSchemes.append(scheme)
            }
    }

    override func tearDown() {
        generator = nil
        xcodebuildController = nil
        buildGraphInspector = nil
        simulatorController = nil
        testsCacheTemporaryDirectory = nil
        generatorFactory = nil
        contentHasher = nil
        cacheStorageFactory = nil
        cacheStorage = nil
        testedSchemes = []
        runMetadataStorage = nil
        uploadResultBundleService = nil
        derivedDataLocator = nil
        createTestService = nil
        resolveTestImpactBaselineService = nil
        createTestImpactRunService = nil
        gitHistoryService = nil
        gitController = nil
        ciController = nil
        testQuarantineService = nil
        serverEnvironmentService = nil
        shardPlanService = nil
        shardService = nil
        subject = nil
        super.tearDown()
    }

    func test_validateParameters_noParameters() throws {
        try TestService.validateParameters(testTargets: [], skipTestTargets: [])
    }

    func test_validateParameters_nonConflictingParameters_target() throws {
        try TestService.validateParameters(
            testTargets: [TestIdentifier(string: "test1")],
            skipTestTargets: [TestIdentifier(string: "test1/class1")]
        )
    }

    func test_validateParameters_with_testTargets_and_no_skipTestTargets() throws {
        try TestService.validateParameters(
            testTargets: [TestIdentifier(target: "TestTarget", class: "TestClass")],
            skipTestTargets: []
        )
    }

    func test_validateParameters_nonConflictingParameters_targetClass() throws {
        try TestService.validateParameters(
            testTargets: [TestIdentifier(string: "test1/class1")],
            skipTestTargets: [TestIdentifier(string: "test1/class1/method1")]
        )
    }

    func test_validateParameters_conflictingParameters_target_doesNotThrow() throws {
        let testTargets = try [TestIdentifier(string: "test1")]
        let skipTestTargets = try [TestIdentifier(string: "test2")]
        XCTAssertNoThrow(
            try TestService.validateParameters(
                testTargets: testTargets,
                skipTestTargets: skipTestTargets
            )
        )
    }

    func test_validateParameters_conflictingParameters_targetClass_doesNotThrow() throws {
        let testTargets = try [TestIdentifier(string: "test1/class1")]
        let skipTestTargets = try [TestIdentifier(string: "test1/class2")]
        XCTAssertNoThrow(
            try TestService.validateParameters(
                testTargets: testTargets,
                skipTestTargets: skipTestTargets
            )
        )
    }

    func test_validateParameters_conflictingParameters_targetClassMethod_doesNotThrow() throws {
        let testTargets = try [TestIdentifier(string: "test1/class1/method1")]
        let skipTestTargets = try [TestIdentifier(string: "test1/class2/method2")]
        XCTAssertNoThrow(
            try TestService.validateParameters(
                testTargets: testTargets,
                skipTestTargets: skipTestTargets
            )
        )
    }

    func test_validateParameters_duplicatedParameters_target() throws {
        let testTargets = try [TestIdentifier(string: "test1")]
        let skipTestTargets = try [TestIdentifier(string: "test1")]
        let error = TestServiceError.duplicatedTestTargets(Set(testTargets))
        XCTAssertThrowsSpecific(
            try TestService.validateParameters(
                testTargets: testTargets,
                skipTestTargets: skipTestTargets
            ),
            error
        )
    }

    func test_validateParameters_duplicatedParameters_targetClass() throws {
        let testTargets = try [TestIdentifier(string: "test1/class1")]
        let skipTestTargets = try [TestIdentifier(string: "test1/class1")]
        let error = TestServiceError.duplicatedTestTargets(Set(testTargets))
        XCTAssertThrowsSpecific(
            try TestService.validateParameters(
                testTargets: testTargets,
                skipTestTargets: skipTestTargets
            ),
            error
        )
    }

    func test_validateParameters_duplicatedParameters_targetClassMethod() throws {
        let testTargets = try [TestIdentifier(string: "test1/class1/method1")]
        let skipTestTargets = try [TestIdentifier(string: "test1/class1/method1")]
        let error = TestServiceError.duplicatedTestTargets(Set(testTargets))
        XCTAssertThrowsSpecific(
            try TestService.validateParameters(
                testTargets: testTargets,
                skipTestTargets: skipTestTargets
            ),
            error
        )
    }

    func test_throws_when_shard_planning_flags_are_passed_without_build_only() async {
        await XCTAssertThrowsSpecific(
            {
                try await testRun(
                    path: try temporaryPath(),
                    action: .test,
                    shardTotal: 5
                )
            },
            TestServiceError.shardPlanningRequiresBuildOnly
        )
    }

    func test_throws_when_shard_index_is_passed_without_without_building() async {
        await XCTAssertThrowsSpecific(
            {
                try await testRun(
                    path: try temporaryPath(),
                    action: .test,
                    shardIndex: 0
                )
            },
            TestServiceError.shardIndexRequiresWithoutBuilding
        )
    }

    func test_throws_when_shard_index_is_passed_without_full_handle() async {
        // Given
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: nil))

        // When / Then
        await XCTAssertThrowsSpecific(
            {
                try await testRun(
                    path: try temporaryPath(),
                    action: .testWithoutBuilding,
                    shardIndex: 0
                )
            },
            TestServiceError.shardingRequiresFullHandle
        )
    }

    func test_throws_an_error_when_config_is_not_for_generated_project() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testXcodeProject()))
        given(generator)
            .generateWithGraph(path: .value(path), options: .any)
            .willReturn((path, .test(), MapperEnvironment()))

        // When
        await XCTAssertThrowsSpecific(
            {
                try await testRun(
                    path: path
                )
            },
            TuistConfigError
                .notAGeneratedProjectNorSwiftPackage(
                    errorMessageOverride:
                    "The 'tuist test' command is for generated projects or Swift packages. Please use 'tuist xcodebuild test' instead."
                )
        )
    }

    func test_run_generates_project() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        given(generator)
            .generateWithGraph(path: .value(path), options: .any)
            .willReturn((path, .test(), MapperEnvironment()))
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            path: path
        )
    }

    func test_run_tests_with_specified_arch() async throws {
        // Given
        givenGenerator()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "App-Workspace"),
                    Scheme.test(name: "TestScheme"),
                ]
            )
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any, testPlan: .any, testTargets: .any, skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willProduce { scheme, _, _, _, _, _ in
                GraphTarget.test(
                    target: Target.test(
                        name: scheme.name
                    )
                )
            }
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, .test(workspace: .test(schemes: [.test(name: "TestScheme")])),
                    MapperEnvironment()
                )
            }
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .value(true),
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willReturn(())

        // When / Then
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath(),
            rosetta: true
        )
    }

    func test_run_tests_with_passthrough_destination() async throws {
        // Given
        givenGenerator()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, .test(workspace: .test(schemes: [.test(name: "TestScheme")])),
                    MapperEnvironment()
                )
            }
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any, testPlan: .any, testTargets: .any, skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(
                .test(target: .test(destinations: [.iPhone, .mac]))
            )
        given(simulatorController)
            .findAvailableDevice(udid: .any)
            .willReturn(.test(device: .test(name: "Test iPhone")))

        // When
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath(),
            passthroughXcodeBuildArguments: ["-destination", "id=device-id"]
        )

        // Then
        verify(simulatorController)
            .findAvailableDevice(
                platform: .any,
                version: .any,
                minVersion: .any,
                deviceName: .any
            )
            .called(0)
        verify(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .value(.test(device: .test(name: "Test iPhone"))),
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .called(1)
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .value(nil),
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .value(["-destination", "id=device-id"])
            )
            .called(1)
    }

    func test_run_bumps_coverage_counters_atomically_when_coverage_is_uploaded() async throws {
        for uploadsCoverage in [true, false] {
            try await withMockedEnvironment {
                Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = uploadsCoverage ? "1" : "0"
                // Given
                xcodebuildController.reset()
                given(xcodebuildController)
                    .test(
                        .any, scheme: .any, clean: .any, destination: .any, action: .any, rosetta: .any,
                        derivedDataPath: .any, resultBundlePath: .any, arguments: .any, retryCount: .any,
                        testTargets: .any, skipTestTargets: .any, testPlanConfiguration: .any,
                        passthroughXcodeBuildArguments: .any
                    )
                    .willProduce { _, _, _, _, _, _, _, _, _, _, _, _, _, _ in }
                givenGenerator()
                given(configLoader)
                    .loadConfig(path: .any)
                    .willReturn(.test(project: .testGeneratedProject()))
                given(generator)
                    .generateWithGraph(path: .any, options: .any)
                    .willProduce { path, _ in
                        (path, .test(workspace: .test(schemes: [.test(name: "TestScheme")])), MapperEnvironment())
                    }
                given(buildGraphInspector)
                    .testableTarget(
                        scheme: .any, testPlan: .any, testTargets: .any, skipTestTargets: .any,
                        graphTraverser: .any,
                        action: .any
                    )
                    .willReturn(.test(target: .test(destinations: [.iPhone, .mac])))
                given(simulatorController)
                    .findAvailableDevice(udid: .any)
                    .willReturn(.test(device: .test(name: "Test iPhone")))

                // When
                try await testRun(
                    schemeName: "TestScheme",
                    path: try temporaryPath(),
                    passthroughXcodeBuildArguments: ["-destination", "id=device-id"]
                )

                // Then
                let expected = uploadsCoverage
                    ? AtomicCoverageCounters.adding(to: ["-destination", "id=device-id"])
                    : ["-destination", "id=device-id"]
                verify(xcodebuildController)
                    .test(
                        .any, scheme: .any, clean: .any, destination: .any, action: .any, rosetta: .any,
                        derivedDataPath: .any, resultBundlePath: .any, arguments: .any, retryCount: .any,
                        testTargets: .any, skipTestTargets: .any, testPlanConfiguration: .any,
                        passthroughXcodeBuildArguments: .value(expected)
                    )
                    .called(1)
            }
        }
    }

    func test_run_tests_for_only_specified_scheme() async throws {
        // Given
        givenGenerator()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "App-Workspace"),
                    Scheme.test(name: "TestScheme"),
                ]
            )
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any, testPlan: .any, testTargets: .any, skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willProduce { scheme, _, _, _, _, _ in
                GraphTarget.test(
                    target: Target.test(
                        name: scheme.name
                    )
                )
            }
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, .test(workspace: .test(schemes: [.test(name: "TestScheme")])),
                    MapperEnvironment()
                )
            }
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath()
        )

        // Then
        XCTAssertEqual(testedSchemes, ["TestScheme"])
    }

    func test_run_tests_all_project_schemes() async throws {
        // Given
        givenGenerator()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "TestScheme"),
                ]
            )
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectSchemeOne"),
                    Scheme.test(name: "ProjectSchemeTwo"),
                ]
            )
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, .test(), MapperEnvironment())
            }
        try await fileSystem.touch(
            testsCacheTemporaryDirectory.path.appending(component: "A")
        )
        try await fileSystem.touch(
            testsCacheTemporaryDirectory.path.appending(component: "B")
        )
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            path: try temporaryPath()
        )

        // Then
        XCTAssertEqual(
            testedSchemes,
            [
                "ProjectSchemeOne",
                "ProjectSchemeTwo",
            ]
        )
    }

    func test_run_tests_all_project_schemes_uses_unique_result_bundle_paths_when_cloud_is_configured() async throws {
        // Given
        givenGenerator()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectSchemeOne"),
                    Scheme.test(name: "ProjectSchemeTwo"),
                ]
            )
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, .test(), MapperEnvironment())
            }
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        let runsCacheDirectory = try temporaryPath()
        given(cacheDirectoriesProvider)
            .cacheDirectory(for: .value(.runs))
            .willReturn(runsCacheDirectory)

        let firstResultBundlePath = runsCacheDirectory
            .appending(components: "run-id", "\(Constants.resultBundleName)-ProjectSchemeOne.xcresult")
        let secondResultBundlePath = runsCacheDirectory
            .appending(components: "run-id", "\(Constants.resultBundleName)-ProjectSchemeTwo.xcresult")

        // When
        try await testRun(
            path: try temporaryPath()
        )

        // Then
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .value("ProjectSchemeOne"),
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .value(firstResultBundlePath),
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .value("ProjectSchemeTwo"),
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .value(secondResultBundlePath),
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    func test_run_tests_all_project_schemes_uses_unique_given_result_bundle_paths() async throws {
        // Given
        givenGenerator()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectSchemeOne"),
                    Scheme.test(name: "ProjectSchemeTwo"),
                ]
            )
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, .test(), MapperEnvironment())
            }
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        let resultBundlePath = try temporaryPath().appending(component: "results.xcresult")
        let firstResultBundlePath = resultBundlePath.parentDirectory
            .appending(component: "results-ProjectSchemeOne.xcresult")
        let secondResultBundlePath = resultBundlePath.parentDirectory
            .appending(component: "results-ProjectSchemeTwo.xcresult")

        // When
        try await testRun(
            path: try temporaryPath(),
            resultBundlePath: resultBundlePath
        )

        // Then
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .value("ProjectSchemeOne"),
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .value(firstResultBundlePath),
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .value("ProjectSchemeTwo"),
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .value(secondResultBundlePath),
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    func test_run_tests_all_project_schemes_merges_per_scheme_result_bundles_into_requested_path() async throws {
        // Given
        givenGenerator()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectSchemeOne"),
                    Scheme.test(name: "ProjectSchemeTwo"),
                ]
            )
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, .test(), MapperEnvironment())
            }
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))
        given(xcResultToolController)
            .merge(.any, into: .any)
            .willReturn()

        let resultBundlePath = try temporaryPath().appending(component: "results.xcresult")
        let firstResultBundlePath = resultBundlePath.parentDirectory
            .appending(component: "results-ProjectSchemeOne.xcresult")
        let secondResultBundlePath = resultBundlePath.parentDirectory
            .appending(component: "results-ProjectSchemeTwo.xcresult")
        // Simulate xcodebuild writing a per-scheme result bundle for each scheme.
        try FileManager.default.createDirectory(
            atPath: firstResultBundlePath.pathString, withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            atPath: secondResultBundlePath.pathString, withIntermediateDirectories: true
        )

        // When
        try await testRun(
            path: try temporaryPath(),
            resultBundlePath: resultBundlePath
        )

        // Then
        verify(xcResultToolController)
            .merge(
                .value([firstResultBundlePath, secondResultBundlePath]),
                into: .value(resultBundlePath)
            )
            .called(1)
    }

    func test_run_uploads_to_local_cache_storage_when_no_upload() async throws {
        // Given
        givenGenerator()

        let projectPathOne = try temporaryPath().appending(component: "ProjectOne")
        let schemeOne = Scheme.test(
            name: "ProjectSchemeOne",
            testAction: .test(
                targets: [
                    .test(target: TargetReference(projectPath: projectPathOne, name: "TargetA")),
                ]
            )
        )

        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([schemeOne])

        var environment = MapperEnvironment()
        environment.initialGraph = .test(
            projects: [
                projectPathOne: .test(
                    path: projectPathOne,
                    targets: [
                        .test(name: "TargetA", bundleId: "dev.tuist.TargetA"),
                    ],
                    schemes: [
                        .test(
                            name: "ProjectSchemeOne",
                            testAction: .test(
                                targets: [
                                    .test(
                                        target: TargetReference(
                                            projectPath: projectPathOne, name: "TargetA"
                                        )
                                    ),
                                ]
                            )
                        ),
                    ]
                ),
            ]
        )
        environment.targetTestHashes = [
            projectPathOne: [
                "TargetA": "hash-a",
            ],
        ]
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path,
                    .test(
                        projects: [
                            projectPathOne: .test(
                                path: projectPathOne,
                                targets: [
                                    .test(name: "TargetA"),
                                ],
                                schemes: [schemeOne]
                            ),
                        ]
                    ),
                    environment
                )
            }
        let localCacheStorage = MockCacheStoring()
        given(cacheStorageFactory)
            .cacheLocalStorage()
            .willReturn(localCacheStorage)
        given(localCacheStorage)
            .store(.any, cacheCategory: .any)
            .willReturn([])
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            noUpload: true,
            path: try temporaryPath()
        )

        // Then
        verify(localCacheStorage)
            .store(.any, cacheCategory: .any)
            .called(1)

        verify(cacheStorage)
            .store(.any, cacheCategory: .any)
            .called(0)
    }

    func test_run_uploads_build_run_using_passthrough_derived_data_path() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        let projectPath = path.appending(component: "Project")
        let passthroughDerivedDataPath = path.appending(component: "passthrough-derived-data")
        let activityLogPath = passthroughDerivedDataPath.appending(
            components: "Logs", "Build", "activity.xcactivitylog"
        )
        let scheme = Scheme.test(
            name: "AppTests",
            testAction: .test(
                targets: [
                    .test(target: TargetReference(projectPath: projectPath, name: "AppTests")),
                ],
                configurationName: "App Debug"
            )
        )

        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([scheme])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any, testPlan: .any, testTargets: .any, skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(.test(target: .test(name: "AppTests")))

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path,
                    .test(
                        workspace: .test(schemes: [scheme]),
                        projects: [
                            projectPath: .test(
                                path: projectPath,
                                targets: [.test(name: "AppTests")],
                                schemes: [scheme]
                            ),
                        ]
                    ),
                    MapperEnvironment()
                )
            }

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(
                .test(
                    project: .testGeneratedProject(),
                    fullHandle: "tuist/tuist",
                    url: try XCTUnwrap(URL(string: "https://example.com"))
                )
            )

        xcodeBuildArgumentParser.reset()
        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(.test(derivedDataPath: passthroughDerivedDataPath))

        var mostRecentActivityLogProjectDirectory: AbsolutePath?
        xcActivityLogController.reset()
        given(xcActivityLogController)
            .mostRecentActivityLogFile(projectDerivedDataDirectory: .any, filter: .any)
            .willProduce { directory, _ in
                mostRecentActivityLogProjectDirectory = directory
                return .test(path: activityLogPath)
            }

        given(uploadBuildRunService)
            .uploadBuildRun(
                activityLogPath: .any,
                projectPath: .any,
                config: .any,
                scheme: .any,
                configuration: .any
            )
            .willReturn(try XCTUnwrap(URL(string: "https://tuist.dev/test")))

        // When
        try await testRun(
            path: path,
            passthroughXcodeBuildArguments: ["-derivedDataPath", passthroughDerivedDataPath.pathString]
        )

        // Then — derivedDataLocator must NOT have been used; the passthrough path is honored.
        XCTAssertEqual(mostRecentActivityLogProjectDirectory, passthroughDerivedDataPath)
        verify(derivedDataLocator)
            .locate(for: .any)
            .called(0)

        verify(uploadBuildRunService)
            .uploadBuildRun(
                activityLogPath: .value(activityLogPath),
                projectPath: .any,
                config: .any,
                scheme: .any,
                configuration: .value("App Debug")
            )
            .called(1)
    }

    func test_run_tests_individual_scheme() async throws {
        // Given
        givenGenerator()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "TestScheme"),
                ]
            )
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectSchemeOne"),
                    Scheme.test(name: "ProjectSchemeTwo"),
                ]
            )
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path,
                    .test(
                        workspace: .test(schemes: [
                            .test(name: "ProjectSchemeOne"), .test(name: "ProjectSchemeTwo"),
                        ])
                    ),
                    MapperEnvironment()
                )
            }
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))
        try await fileSystem.touch(
            testsCacheTemporaryDirectory.path.appending(component: "A")
        )
        try await fileSystem.touch(
            testsCacheTemporaryDirectory.path.appending(component: "B")
        )

        // When
        try await testRun(
            schemeName: "ProjectSchemeOne",
            path: try temporaryPath()
        )

        // Then
        XCTAssertEqual(testedSchemes, ["ProjectSchemeOne"])
    }

    func test_run_tests_individual_scheme_records_the_test_platform() async throws {
        for (platform, passthroughXcodeBuildArguments, expected) in [
            (nil, ["-destination", "platform=iOS Simulator,id=device-id"], XcodeGraph.Platform.iOS),
            (nil, ["-destination", "id=device-id"], .iOS),
            ("macos", [], .macOS),
        ] as [(String?, [String], XcodeGraph.Platform)] {
            // Given
            runMetadataStorage = RunMetadataStorage()
            givenGenerator()
            given(simulatorController)
                .findAvailableDevice(udid: .any)
                .willReturn(.test(device: .test(udid: "device-id", name: "Test iPhone")))
            given(buildGraphInspector)
                .workspaceSchemes(graphTraverser: .any)
                .willReturn([Scheme.test(name: "ProjectSchemeOne")])
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (path, .test(workspace: .test(schemes: [.test(name: "ProjectSchemeOne")])), MapperEnvironment())
                }
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.test(project: .testGeneratedProject()))

            // When
            try await testRun(
                schemeName: "ProjectSchemeOne",
                path: try temporaryPath(),
                platform: platform,
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
            )

            // Then
            let testPlatform = await runMetadataStorage.testPlatform
            XCTAssertEqual(testPlatform, expected)
        }
    }

    func test_run_tests_requests_the_coverage_baseline_for_the_platform_of_a_simulator_destination_by_id() async throws {
        // Given
        givenGenerator()
        given(simulatorController)
            .findAvailableDevice(udid: .any)
            .willReturn(.test(device: .test(udid: "device-id"), runtime: .test(name: "iOS 26.0")))
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([Scheme.test(name: "ProjectSchemeOne")])
        let testImpactSelector = LockedValue<TestImpactSelector?>(nil)
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                testImpactSelector.mutate { $0 = TestImpactSelector.current }
                return (path, .test(workspace: .test(schemes: [.test(name: "ProjectSchemeOne")])), MapperEnvironment())
            }
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(
                project: .testGeneratedProject(),
                fullHandle: "tuist/tuist",
                testInsights: .init(coverage: .init(upload: true), selectiveTesting: .init(strategy: .coverage, local: true))
            ))

        // When
        try await testRun(
            schemeName: "ProjectSchemeOne",
            path: try temporaryPath(),
            passthroughXcodeBuildArguments: ["-destination", "id=device-id"]
        )

        // Then
        let requestedPlatform = await testImpactSelector.value?.invocation.platform
        XCTAssertEqual(requestedPlatform, .iOS)
        let testPlatform = await runMetadataStorage.testPlatform
        XCTAssertEqual(testPlatform, .iOS)
        verify(simulatorController)
            .findAvailableDevice(udid: .value("device-id"))
            .called(1)
    }

    func test_run_tests_selects_by_coverage_on_ci_without_uploading_coverage_and_not_locally_by_default() async throws {
        for (isCI, selects) in [(true, true), (false, false)] {
            try await withMockedEnvironment {
                if isCI { Environment.mocked?.variables["CI"] = "1" }
                // Given
                givenGenerator()
                given(buildGraphInspector)
                    .workspaceSchemes(graphTraverser: .any)
                    .willReturn([Scheme.test(name: "ProjectSchemeOne")])
                let testImpactSelector = LockedValue<TestImpactSelector?>(nil)
                given(generator)
                    .generateWithGraph(path: .any, options: .any)
                    .willProduce { path, _ in
                        testImpactSelector.mutate { $0 = TestImpactSelector.current }
                        return (
                            path,
                            .test(workspace: .test(schemes: [.test(name: "ProjectSchemeOne")])),
                            MapperEnvironment()
                        )
                    }
                given(configLoader)
                    .loadConfig(path: .any)
                    .willReturn(.test(
                        project: .testGeneratedProject(),
                        fullHandle: "tuist/tuist",
                        testInsights: .init(coverage: .init(upload: false), selectiveTesting: .init(strategy: .coverage))
                    ))

                // When
                try await testRun(schemeName: "ProjectSchemeOne", path: try temporaryPath())

                // Then
                let invocation = await testImpactSelector.value?.invocation
                XCTAssertEqual(invocation != nil, selects, "CI: \(isCI)")
                if selects { XCTAssertEqual(invocation?.coverage, false) }
            }
        }
    }

    func test_selectsHere_selects_on_ci_and_locally_only_when_opted_in() throws {
        let optedOut = Tuist.test(testInsights: .init(selectiveTesting: .init(strategy: .coverage)))
        let optedIn = Tuist.test(testInsights: .init(selectiveTesting: .init(strategy: .coverage, local: true)))

        XCTAssertTrue(TestService.selectsHere(config: optedOut, isCI: true, environment: [:]))
        XCTAssertTrue(TestService.selectsHere(
            config: optedOut, isCI: true, environment: ["TUIST_TEST_SELECTIVE_TESTING_LOCAL": "0"]
        ))
        XCTAssertFalse(TestService.selectsHere(config: optedOut, isCI: false, environment: [:]))
        XCTAssertTrue(TestService.selectsHere(config: optedIn, isCI: false, environment: [:]))
        XCTAssertTrue(TestService.selectsHere(
            config: optedOut, isCI: false, environment: ["TUIST_TEST_SELECTIVE_TESTING_LOCAL": "1"]
        ))
        XCTAssertFalse(TestService.selectsHere(
            config: optedIn, isCI: false, environment: ["TUIST_TEST_SELECTIVE_TESTING_LOCAL": "0"]
        ))
    }

    func test_run_tests_individual_scheme_with_no_test_actions() async throws {
        try await assertSkippedTestReport(emptyScheme: .noTargets)
    }

    func test_throws_when_scheme_does_not_exist_and_initial_graph_is_nil() async throws {
        // Given
        givenGenerator()
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path,
                    .test(
                        projects: [
                            try self.temporaryPath(): .test(schemes: [
                                .test(name: "ProjectSchemeTwo"),
                            ]),
                        ]
                    ),
                    MapperEnvironment()
                )
            }
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When / Then
        await XCTAssertThrowsSpecific(
            try await testRun(
                schemeName: "ProjectSchemeOne",
                path: try temporaryPath()
            ),
            TestServiceError.schemeNotFound(
                scheme: "ProjectSchemeOne",
                existing: ["ProjectSchemeTwo"]
            )
        )
    }

    func test_throws_scheme_does_not_exist_in_initial_graph() async throws {
        // Given
        givenGenerator()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        var environment = MapperEnvironment()
        environment.initialGraph = .test(
            workspace: .test(
                schemes: [.test(name: "ProjectSchemeTwo", testAction: .test(targets: []))]
            ),
            projects: [
                try temporaryPath(): .test(schemes: [.test(name: "ProjectSchemeTwo")]),
            ]
        )
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path,
                    .test(),
                    environment
                )
            }

        // When / Then
        await XCTAssertThrowsSpecific(
            try await testRun(
                schemeName: "ProjectSchemeOne",
                path: try temporaryPath()
            ),
            TestServiceError.schemeNotFound(
                scheme: "ProjectSchemeOne",
                existing: ["ProjectSchemeTwo"]
            )
        )
    }

    func test_skips_running_tests_when_scheme_is_in_initial_graph_only() async throws {
        try await assertSkippedTestReport(emptyScheme: .removed)
    }

    func test_skips_running_tests_when_all_tests_are_cached() async throws {
        try await assertSkippedTestReport(emptyScheme: .workspaceRemoved)
    }

    func test_writes_empty_shard_matrix_when_all_tests_are_cached_and_sharding_is_enabled() async throws {
        try await assertSkippedTestReport(emptyScheme: .workspaceRemoved, action: .build, shardTotal: 2)
    }

    func test_writes_empty_shard_matrix_when_scheme_is_in_initial_graph_only_and_sharding_is_enabled() async throws {
        try await assertSkippedTestReport(emptyScheme: .removed, action: .build, shardTotal: 2)
    }

    func test_writes_empty_shard_matrix_when_scheme_has_no_test_targets_and_sharding_is_enabled() async throws {
        try await assertSkippedTestReport(emptyScheme: .noTargets, action: .build, shardTotal: 2)
    }

    func test_skips_running_tests_when_scheme_has_no_test_plans() async throws {
        try await assertSkippedTestReport(emptyScheme: .noTestPlans)
    }

    func test_writes_empty_shard_matrix_when_scheme_has_no_test_plans() async throws {
        try await assertSkippedTestReport(emptyScheme: .noTestPlans, action: .build, shardTotal: 2)
    }

    func test_build_skips_report_when_scheme_is_removed() async throws {
        try await assertSkippedTestReport(emptyScheme: .removed, action: .build)
    }

    func test_build_skips_report_when_scheme_has_no_test_targets() async throws {
        try await assertSkippedTestReport(emptyScheme: .noTargets, action: .build)
    }

    func test_build_skips_report_when_scheme_has_no_test_plans() async throws {
        try await assertSkippedTestReport(emptyScheme: .noTestPlans, action: .build)
    }

    // swiftlint:disable:next function_body_length
    func test_run_testWithoutBuilding_reports_the_impact_run_the_build_left_in_derived_data() async throws {
        // An unsharded build/test split shares only `-derivedDataPath`: the build-only run leaves its
        // run metadata next to the `.xctestrun`, unless another build replaced the products since.
        for staleMetadata in [false, true] {
            runMetadataStorage = RunMetadataStorage()
            createTestService.reset()
            let path = try temporaryPath().appending(component: "stale-\(staleMetadata)")
            let derivedDataPath = path.appending(component: "DerivedData")
            let buildProductsPath = derivedDataPath.appending(components: "Build", "Products")
            try await fileSystem.makeDirectory(at: buildProductsPath)
            let xctestrunPath = buildProductsPath.appending(component: "App_iphonesimulator.xctestrun")
            let metadataPath = buildProductsPath.appending(component: RunMetadata.fileName)
            try Data().write(to: xctestrunPath.url)
            try await fileSystem.writeAsJSON(
                RunMetadata(
                    graph: nil,
                    binaryCacheItems: [:],
                    selectiveTestingCacheItems: [:],
                    targetContentHashSubhashes: [:],
                    buildRunId: nil,
                    testImpactRunId: "IMPACT-RUN-ID"
                ),
                at: metadataPath
            )
            let buildDate = Date(timeIntervalSince1970: 1_000_000)
            try FileManager.default.setAttributes([.modificationDate: buildDate], ofItemAtPath: metadataPath.pathString)
            try FileManager.default.setAttributes(
                [.modificationDate: staleMetadata ? buildDate.addingTimeInterval(60) : buildDate],
                ofItemAtPath: xctestrunPath.pathString
            )
            givenSkippedTestsGraph(emptyScheme: .removed, path: path)
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))
            given(xcodebuildController)
                .version()
                .willReturn(nil)
            var uploadedImpactRunIds: [String?] = []
            given(createTestService)
                .createTest(
                    fullHandle: .any, serverURL: .any, id: .any, testSummary: .any,
                    buildRunId: .any, gitBranch: .any, gitCommitSHA: .any, gitRef: .any,
                    gitRemoteURLOrigin: .any, isCI: .any, modelIdentifier: .any,
                    macOSVersion: .any, xcodeVersion: .any, ciRunId: .any,
                    ciProjectHandle: .any, ciHost: .any, ciProvider: .any,
                    shardPlanId: .any, shardIndex: .any, onlyTestIdentifiers: .any, skipTestIdentifiers: .any,
                    stressNewTests: .any, gitHistory: .any, coverage: .any, coverageEnabled: .any,
                    testImpactRunId: .any
                )
                .willProduce { _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, impactRunId in
                    uploadedImpactRunIds.append(impactRunId)
                    return .init(
                        duration: 0, id: "test-id", project_id: 1, test_case_runs: [],
                        _type: .test, url: "https://tuist.dev/tuist/tuist/tests/test-runs/test-id"
                    )
                }

            try await testRun(
                schemeName: "ProjectSchemeOne",
                path: path,
                action: .testWithoutBuilding,
                passthroughXcodeBuildArguments: ["-derivedDataPath", derivedDataPath.pathString],
                skipQuarantine: true,
                mode: .remote
            )

            XCTAssertEqual(uploadedImpactRunIds, [staleMetadata ? nil : "IMPACT-RUN-ID"])
        }
    }

    func test_build_skips_report_when_workspace_scheme_is_removed() async throws {
        try await assertSkippedTestReport(emptyScheme: .workspaceRemoved, action: .build)
    }

    func test_empty_shard_matrix_without_full_handle() async throws {
        try await assertSkippedTestReport(emptyScheme: .removed, action: .build, shardTotal: 2, fullHandle: nil)
    }

    func test_skipped_report_links_the_coverage_run_when_hashing_skipped_every_module() async throws {
        try await assertSkippedTestReport(emptyScheme: .workspaceRemoved, testImpactRunID: "impact-run")
    }

    func test_sharded_skipped_report_links_the_coverage_run_when_hashing_skipped_every_module() async throws {
        try await assertSkippedTestReport(
            emptyScheme: .workspaceRemoved,
            action: .build,
            shardTotal: 2,
            testImpactRunID: "impact-run"
        )
    }

    func test_skips_running_tests_when_all_tests_are_cached_with_a_custom_result_bundle_path()
        async throws
    {
        try await withMockedDependencies {
            // Given
            givenGenerator()
            var environment = MapperEnvironment()
            environment.initialGraph = .test(
                projects: [
                    try temporaryPath(): .test(schemes: [.test(name: "ProjectSchemeOne")]),
                ]
            )
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.test(project: .testGeneratedProject()))
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (
                        path,
                        .test(),
                        environment
                    )
                }

            let resultBundlePath = try temporaryPath()
                .appending(component: "test.xcresult")

            // When
            try await testRun(
                path: try temporaryPath(),
                resultBundlePath: resultBundlePath
            )

            // Then
            XCTAssertEmpty(testedSchemes)
            XCTAssertStandardOutput(pattern: "There are no tests to run, finishing early")
        }
    }

    func test_skips_scheme_without_buildable_targets_for_build_action() async throws {
        try await withMockedDependencies {
            // Given
            givenGenerator()
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.default)

            let projectPath = try temporaryPath().appending(component: "Project")
            let scheme = Scheme.test(
                name: "AllTests",
                testAction: .test(
                    targets: [
                        .test(target: TargetReference(projectPath: projectPath, name: "TargetA")),
                    ]
                )
            )
            // Reset so testableTarget resolves to nil; setUp registers a default non-nil stub that
            // would otherwise be matched first.
            buildGraphInspector.reset()
            given(buildGraphInspector)
                .testableSchemes(graphTraverser: .any)
                .willReturn([])
            given(buildGraphInspector)
                .buildArguments(project: .any, target: .any, configuration: .any, skipSigning: .any)
                .willReturn([])
            given(buildGraphInspector)
                .workspaceSchemes(graphTraverser: .any)
                .willReturn([scheme])
            // The scheme still references a test target, but every testable is excluded (e.g. by
            // selective testing or --skip-test-targets), so there is nothing buildable left.
            given(buildGraphInspector)
                .testableTarget(
                    scheme: .any,
                    testPlan: .any,
                    testTargets: .any,
                    skipTestTargets: .any,
                    graphTraverser: .any,
                    action: .any
                )
                .willReturn(nil)

            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (
                        path,
                        .test(
                            projects: [
                                projectPath: .test(
                                    path: projectPath,
                                    targets: [.test(name: "TargetA")],
                                    schemes: [scheme]
                                ),
                            ]
                        ),
                        MapperEnvironment()
                    )
                }

            // When / Then: finishes successfully without throwing schemeWithoutTestableTargets
            try await testRun(
                path: try temporaryPath(),
                action: .build,
                skipTestTargets: [try TestIdentifier(string: "TargetA")]
            )

            XCTAssertEmpty(testedSchemes)
            XCTAssertStandardOutput(pattern: "has no testable targets to build, skipping")
        }
    }

    func test_run_tests_when_part_is_cached() async throws {
        try await withMockedDependencies {
            // Given
            givenGenerator()
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.default)
            given(buildGraphInspector)
                .testableSchemes(graphTraverser: .any)
                .willReturn([])

            let projectPathOne = try temporaryPath().appending(component: "ProjectOne")
            let schemeOne = Scheme.test(
                name: "ProjectSchemeOne",
                testAction: .test(
                    targets: [
                        .test(target: TargetReference(projectPath: projectPathOne, name: "TargetA")),
                    ]
                )
            )
            let schemeTwo = Scheme.test(
                name: "ProjectSchemeTwo",
                testAction: .test(
                    targets: []
                )
            )

            given(buildGraphInspector)
                .workspaceSchemes(graphTraverser: .any)
                .willReturn([schemeOne, schemeTwo])
            given(buildGraphInspector)
                .testableTarget(
                    scheme: .any,
                    testPlan: .any,
                    testTargets: .any,
                    skipTestTargets: .any,
                    graphTraverser: .any,
                    action: .any
                )
                .willReturn(.test())

            var environment = MapperEnvironment()
            environment.initialGraph = .test(
                projects: [
                    projectPathOne: .test(
                        path: projectPathOne,
                        targets: [
                            .test(name: "TargetA", bundleId: "io.tuist.TargetA"),
                            .test(name: "TargetB", bundleId: "io.tuist.TargetB"),
                            .test(name: "TargetC", bundleId: "io.tuist.TargetC"),
                        ],
                        schemes: [
                            .test(
                                name: "ProjectSchemeOne",
                                testAction: .test(
                                    targets: [
                                        .test(
                                            target: TargetReference(
                                                projectPath: projectPathOne, name: "TargetA"
                                            )
                                        ),
                                        .test(
                                            target: TargetReference(
                                                projectPath: projectPathOne, name: "TargetB"
                                            )
                                        ),
                                    ]
                                )
                            ),
                            .test(
                                name: "ProjectSchemeTwo",
                                testAction: .test(
                                    targets: [
                                        .test(
                                            target: TargetReference(
                                                projectPath: projectPathOne, name: "TargetC"
                                            )
                                        ),
                                    ]
                                )
                            ),
                        ]
                    ),
                ]
            )
            environment.targetTestHashes = [
                projectPathOne: [
                    "TargetA": "hash-a",
                    "TargetB": "hash-b",
                    "TargetC": "hash-c",
                ],
            ]
            environment.targetTestCacheItems = [
                projectPathOne: [
                    "TargetB": .test(
                        source: .local,
                        cacheCategory: .selectiveTests
                    ),
                    "TargetC": .test(
                        source: .remote,
                        cacheCategory: .selectiveTests
                    ),
                ],
            ]
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (
                        path,
                        .test(
                            projects: [
                                projectPathOne: .test(
                                    path: projectPathOne,
                                    targets: [
                                        .test(name: "TargetA"),
                                        .test(name: "TargetB"),
                                    ],
                                    schemes: [schemeOne, schemeTwo]
                                ),
                            ]
                        ),
                        environment
                    )
                }

            // When
            try await testRun(
                path: try temporaryPath()
            )

            // Then
            XCTAssertEqual(testedSchemes, ["ProjectSchemeOne"])
            XCTAssertStandardOutput(
                pattern:
                "The following targets have not changed since the last successful run and will be skipped: TargetB, TargetC"
            )
            let selectiveTestingCacheItems = await runMetadataStorage.selectiveTestingCacheItems
            XCTAssertEqual(
                selectiveTestingCacheItems,
                [
                    projectPathOne: [
                        "TargetA": .test(
                            name: "TargetA",
                            hash: "hash-a",
                            source: .miss,
                            cacheCategory: .selectiveTests
                        ),
                        "TargetB": .test(
                            source: .local,
                            cacheCategory: .selectiveTests
                        ),
                        "TargetC": .test(
                            source: .remote,
                            cacheCategory: .selectiveTests
                        ),
                    ],
                ]
            )
            verify(cacheStorage)
                .store(
                    .value(
                        [
                            CacheStorableItem(name: "TargetA", hash: "hash-a"): [],
                        ]
                    ),
                    cacheCategory: .value(.selectiveTests)
                )
                .called(1)
        }
    }

    func test_run_captures_test_modules_skipped_by_selective_testing_in_the_test_run_report() async throws {
        try await withMockedDependencies {
            // Given
            givenGenerator()
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))

            let projectPath = try temporaryPath().appending(component: "Project")
            let schemeOne = Scheme.test(
                name: "SchemeOne",
                testAction: .test(
                    targets: [.test(target: TargetReference(projectPath: projectPath, name: "TargetA"))]
                )
            )
            let schemeTwo = Scheme.test(name: "SchemeTwo", testAction: .test(targets: []))
            given(buildGraphInspector)
                .workspaceSchemes(graphTraverser: .any)
                .willReturn([schemeOne, schemeTwo])

            var environment = MapperEnvironment()
            environment.initialGraph = .test(
                projects: [
                    projectPath: .test(
                        path: projectPath,
                        targets: [
                            .test(name: "TargetA", bundleId: "dev.tuist.TargetA"),
                            .test(name: "TargetB", bundleId: "dev.tuist.TargetB"),
                            .test(name: "TargetC", bundleId: "dev.tuist.TargetC"),
                        ],
                        schemes: [
                            .test(
                                name: "SchemeOne",
                                testAction: .test(
                                    targets: [
                                        .test(target: TargetReference(projectPath: projectPath, name: "TargetA")),
                                        .test(target: TargetReference(projectPath: projectPath, name: "TargetB")),
                                    ]
                                )
                            ),
                            .test(
                                name: "SchemeTwo",
                                testAction: .test(
                                    targets: [.test(target: TargetReference(projectPath: projectPath, name: "TargetC"))]
                                )
                            ),
                        ]
                    ),
                ]
            )
            environment.targetTestHashes = [
                projectPath: ["TargetA": "hash-a", "TargetB": "hash-b", "TargetC": "hash-c"],
            ]
            environment.targetTestCacheItems = [
                projectPath: [
                    "TargetB": .test(source: .local, cacheCategory: .selectiveTests),
                    "TargetC": .test(source: .remote, cacheCategory: .selectiveTests),
                ],
            ]
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (
                        path,
                        .test(
                            projects: [
                                projectPath: .test(
                                    path: projectPath,
                                    targets: [.test(name: "TargetA")],
                                    schemes: [schemeOne, schemeTwo]
                                ),
                            ]
                        ),
                        environment
                    )
                }

            xcResultService.reset()
            given(xcResultService)
                .coveredFilePaths(path: .any)
                .willReturn(nil)
            given(xcResultService)
                .parse(path: .any, rootDirectory: .any)
                .willReturn(nil)
            given(xcResultService)
                .parseTestStatuses(path: .any)
                .willReturn(
                    TestResultStatuses(testCases: [
                        .init(name: "testA", testSuite: "SuiteA", module: "TargetA", status: .passed),
                        .init(name: "testB", testSuite: "SuiteA", module: "TargetA", status: .skipped),
                    ])
                )

            // When
            try await testRun(path: try temporaryPath())

            // Then
            XCTAssertEqual(testedSchemes, ["SchemeOne"])
            let testRunReports = await runMetadataStorage.testRunReports
            XCTAssertEqual(
                testRunReports,
                [
                    RunReportTestRun(
                        scheme: "SchemeOne",
                        totalTests: 2,
                        skippedTests: 1,
                        failedTestNames: [],
                        ranTestModules: 1,
                        skippedTestModules: 1
                    ),
                ]
            )
        }
    }

    func test_run_tests_stores_only_test_target_hashes_not_dependency_hashes() async throws {
        try await withMockedDependencies {
            // Given
            // TargetATests (.unitTests) depends on FrameworkA (.framework).
            // targetTestHashes contains hashes for both. Only the test target's hash
            // should be stored — the framework hash is already encoded in the test target hash.
            givenGenerator()
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.default)
            given(buildGraphInspector)
                .testableSchemes(graphTraverser: .any)
                .willReturn([])

            let projectPath = try temporaryPath().appending(component: "Project")
            let scheme = Scheme.test(
                name: "UnitTests",
                testAction: .test(
                    targets: [
                        .test(target: TargetReference(projectPath: projectPath, name: "TargetATests")),
                    ]
                )
            )

            given(buildGraphInspector)
                .workspaceSchemes(graphTraverser: .any)
                .willReturn([scheme])
            given(buildGraphInspector)
                .testableTarget(
                    scheme: .any,
                    testPlan: .any,
                    testTargets: .any,
                    skipTestTargets: .any,
                    graphTraverser: .any,
                    action: .any
                )
                .willReturn(.test())

            let testsTarget = Target.test(name: "TargetATests", product: .unitTests)
            let frameworkTarget = Target.test(name: "FrameworkA", product: .framework)
            let initialGraph = Graph.test(
                projects: [
                    projectPath: .test(
                        path: projectPath,
                        targets: [testsTarget, frameworkTarget],
                        schemes: [scheme]
                    ),
                ],
                dependencies: [
                    .target(name: testsTarget.name, path: projectPath): [
                        .target(name: frameworkTarget.name, path: projectPath),
                    ],
                ]
            )

            var environment = MapperEnvironment()
            environment.initialGraph = initialGraph
            environment.targetTestHashes = [
                projectPath: [
                    "TargetATests": "hash-tests",
                    "FrameworkA": "hash-fw",
                ],
            ]

            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in (path, initialGraph, environment) }

            // When
            try await testRun(path: try temporaryPath())

            // Then: only the test target hash is stored, not the framework dependency
            verify(cacheStorage)
                .store(
                    .value([CacheStorableItem(name: "TargetATests", hash: "hash-tests"): []]),
                    cacheCategory: .value(.selectiveTests)
                )
                .called(1)
            verify(cacheStorage)
                .store(
                    .value([CacheStorableItem(name: "FrameworkA", hash: "hash-fw"): []]),
                    cacheCategory: .value(.selectiveTests)
                )
                .called(0)
        }
    }

    func test_run_tests_caches_passing_targets_when_some_targets_fail() async throws {
        // Given
        let projectPath = try temporaryPath().appending(component: "ProjectOne")
        givenGenerator()

        let scheme = Scheme.test(
            name: "UnitTests",
            testAction: .test(
                targets: [
                    .test(target: .init(projectPath: projectPath, name: "FrameworkATests")),
                    .test(target: .init(projectPath: projectPath, name: "FrameworkBTests")),
                ]
            )
        )
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    scheme,
                ]
            )

        let graph: Graph = .test(
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [
                        .test(
                            name: "FrameworkATests",
                            bundleId: "dev.tuist.FrameworkATests"
                        ),
                        .test(
                            name: "FrameworkBTests",
                            bundleId: "dev.tuist.FrameworkBTests"
                        ),
                    ]
                ),
            ]
        )

        var environment = MapperEnvironment()
        environment.initialGraph = graph
        environment.targetTestHashes = [
            projectPath: [
                "FrameworkATests": "hash-a",
                "FrameworkBTests": "hash-b",
            ],
        ]

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, graph, environment)
            }

        xcodebuildController.reset()

        let xcresultPath = try temporaryPath().appending(component: "bundle.xcresult")
        try await fileSystem.makeDirectory(at: xcresultPath)
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .value(xcresultPath),
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willProduce { _, scheme, _, _, _, _, _, _, _, _, _, _, _, _ in
                self.testedSchemes.append(scheme)
                throw NSError.test()
            }

        given(xcResultService)
            .parse(path: .value(xcresultPath), rootDirectory: .any)
            .willReturn(
                TestSummary(
                    testPlanName: nil,
                    status: .failed,
                    duration: nil,
                    testModules: [
                        TestModule(
                            name: "FrameworkATests",
                            status: .failed,
                            duration: 0,
                            testSuites: [],
                            testCases: [
                                TestCase(
                                    name: "testA",
                                    testSuite: nil,
                                    module: "FrameworkATests",
                                    duration: nil,
                                    status: .failed,
                                    failures: []
                                ),
                            ]
                        ),
                        TestModule(
                            name: "FrameworkBTests",
                            status: .passed,
                            duration: 0,
                            testSuites: [],
                            testCases: [
                                TestCase(
                                    name: "testB",
                                    testSuite: nil,
                                    module: "FrameworkBTests",
                                    duration: nil,
                                    status: .passed,
                                    failures: []
                                ),
                            ]
                        ),
                    ]
                )
            )
        xcResultService.reset()
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(nil)
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(
                TestResultStatuses(testCases: [
                    .init(name: "testA", testSuite: nil, module: "FrameworkATests", status: .failed),
                    .init(name: "testB", testSuite: nil, module: "FrameworkBTests", status: .passed),
                ])
            )

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When / Then
        do {
            try await testRun(
                path: try temporaryPath(),
                resultBundlePath: xcresultPath
            )
            XCTFail("Should throw")
        } catch {}
        XCTAssertEqual(
            testedSchemes,
            [
                "UnitTests",
            ]
        )

        verify(cacheStorage)
            .store(
                .value(
                    [
                        CacheStorableItem(name: "FrameworkATests", hash: "hash-a"): [],
                    ]
                ),
                cacheCategory: .value(.selectiveTests)
            )
            .called(0)

        verify(cacheStorage)
            .store(
                .value(
                    [
                        CacheStorableItem(name: "FrameworkBTests", hash: "hash-b"): [],
                    ]
                ),
                cacheCategory: .value(.selectiveTests)
            )
            .called(1)
    }

    func test_run_tests_preserves_original_error_when_result_bundle_does_not_exist() async throws {
        // Given
        givenGenerator()

        let scheme = Scheme.test(
            name: "UnitTests",
            testAction: .test(
                targets: [
                    .test(target: .init(projectPath: try temporaryPath(), name: "TargetTests")),
                ]
            )
        )
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([scheme])

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, .test(), MapperEnvironment())
            }

        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])

        let xcresultPath = try temporaryPath().appending(component: "bundle.xcresult")
        let originalError = NSError(domain: "xcodebuild", code: 70, userInfo: [
            NSLocalizedDescriptionKey: "Unable to find a device matching the provided destination specifier",
        ])

        xcodebuildController.reset()
        given(xcodebuildController)
            .test(
                .any, scheme: .any, clean: .any, destination: .any, action: .any, rosetta: .any,
                derivedDataPath: .any, resultBundlePath: .value(xcresultPath), arguments: .any,
                retryCount: .any, testTargets: .any, skipTestTargets: .any,
                testPlanConfiguration: .any, passthroughXcodeBuildArguments: .any
            )
            .willProduce { _, scheme, _, _, _, _, _, _, _, _, _, _, _, _ in
                self.testedSchemes.append(scheme)
                throw originalError
            }

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When / Then
        do {
            try await testRun(
                path: try temporaryPath(),
                resultBundlePath: xcresultPath
            )
            XCTFail("Should throw")
        } catch {
            XCTAssertEqual((error as NSError).domain, "xcodebuild")
            XCTAssertEqual((error as NSError).code, 70)
        }
        verify(xcResultService)
            .parseTestStatuses(path: .any)
            .called(0)
    }

    func test_run_tests_preserves_original_error_when_no_test_cases_in_result() async throws {
        // Given
        givenGenerator()

        let scheme = Scheme.test(
            name: "UnitTests",
            testAction: .test(
                targets: [
                    .test(target: .init(projectPath: try temporaryPath(), name: "TargetTests")),
                ]
            )
        )
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([scheme])

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, .test(), MapperEnvironment())
            }

        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])

        let xcresultPath = try temporaryPath().appending(component: "bundle.xcresult")
        try await fileSystem.makeDirectory(at: xcresultPath)

        let originalError = NSError(domain: "xcodebuild", code: 70, userInfo: [
            NSLocalizedDescriptionKey: "Unable to find a device matching the provided destination specifier",
        ])

        xcodebuildController.reset()
        given(xcodebuildController)
            .test(
                .any, scheme: .any, clean: .any, destination: .any, action: .any, rosetta: .any,
                derivedDataPath: .any, resultBundlePath: .value(xcresultPath), arguments: .any,
                retryCount: .any, testTargets: .any, skipTestTargets: .any,
                testPlanConfiguration: .any, passthroughXcodeBuildArguments: .any
            )
            .willProduce { _, scheme, _, _, _, _, _, _, _, _, _, _, _, _ in
                self.testedSchemes.append(scheme)
                throw originalError
            }

        xcResultService.reset()
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(nil)
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When / Then
        do {
            try await testRun(
                path: try temporaryPath(),
                resultBundlePath: xcresultPath
            )
            XCTFail("Should throw")
        } catch {
            XCTAssertEqual((error as NSError).domain, "xcodebuild")
            XCTAssertEqual((error as NSError).code, 70)
        }
    }

    func test_run_tests_when_part_is_cached_and_scheme_is_passed() async throws {
        try await withMockedDependencies {
            // Given
            givenGenerator()

            let projectPathOne = try temporaryPath().appending(component: "ProjectOne")
            let schemeOne = Scheme.test(
                name: "ProjectSchemeOne",
                testAction: .test(
                    targets: [
                        .test(target: TargetReference(projectPath: projectPathOne, name: "TargetA")),
                    ]
                )
            )
            let schemeTwo = Scheme.test(
                name: "ProjectSchemeTwo",
                testAction: .test(
                    targets: [
                        .test(target: TargetReference(projectPath: projectPathOne, name: "TargetD")),
                    ]
                )
            )

            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.test(project: .testGeneratedProject()))
            given(buildGraphInspector)
                .workspaceSchemes(graphTraverser: .any)
                .willReturn([schemeOne, schemeTwo])
            given(buildGraphInspector)
                .testableTarget(
                    scheme: .any,
                    testPlan: .any,
                    testTargets: .any,
                    skipTestTargets: .any,
                    graphTraverser: .any,
                    action: .any
                )
                .willReturn(.test())
            var environment = MapperEnvironment()
            environment.initialGraph = .test(
                projects: [
                    projectPathOne: .test(
                        path: projectPathOne,
                        targets: [
                            .test(name: "TargetA", bundleId: "dev.tuist.TargetA"),
                            .test(name: "TargetB", bundleId: "dev.tuist.TargetB"),
                            .test(name: "TargetC", bundleId: "dev.tuist.TargetC"),
                            .test(name: "TargetD", bundleId: "dev.tuist.TargetD"),
                        ],
                        schemes: [
                            .test(
                                name: "ProjectSchemeOne",
                                testAction: .test(
                                    targets: [
                                        .test(
                                            target: TargetReference(
                                                projectPath: projectPathOne, name: "TargetA"
                                            )
                                        ),
                                        .test(
                                            target: TargetReference(
                                                projectPath: projectPathOne, name: "TargetB"
                                            )
                                        ),
                                    ]
                                )
                            ),
                            .test(
                                name: "ProjectSchemeTwo",
                                testAction: .test(
                                    targets: [
                                        .test(
                                            target: TargetReference(
                                                projectPath: projectPathOne, name: "TargetC"
                                            )
                                        ),
                                        .test(
                                            target: TargetReference(
                                                projectPath: projectPathOne, name: "TargetD"
                                            )
                                        ),
                                    ]
                                )
                            ),
                        ]
                    ),
                ]
            )
            environment.targetTestHashes = [
                projectPathOne: [
                    "TargetA": "hash-a",
                    "TargetB": "hash-b",
                    "TargetC": "hash-c",
                    "TargetD": "hash-d",
                ],
            ]
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (
                        path,
                        .test(
                            projects: [
                                projectPathOne: .test(
                                    path: projectPathOne,
                                    targets: [
                                        .test(name: "TargetA"),
                                        .test(name: "TargetB"),
                                        .test(name: "TargetC"),
                                        .test(name: "TargetD"),
                                    ],
                                    schemes: [schemeOne, schemeTwo]
                                ),
                            ]
                        ),
                        environment
                    )
                }

            // When
            try await testRun(
                schemeName: "ProjectSchemeTwo",
                path: try temporaryPath()
            )

            // Then
            XCTAssertEqual(testedSchemes, ["ProjectSchemeTwo"])
            XCTAssertStandardOutput(
                pattern:
                "The following targets have not changed since the last successful run and will be skipped: TargetC"
            )
            verify(cacheStorage)
                .store(
                    .value(
                        [
                            CacheStorableItem(name: "TargetD", hash: "hash-d"): [],
                        ]
                    ),
                    cacheCategory: .value(.selectiveTests)
                )
                .called(1)
        }
    }

    func test_run_tests_when_part_is_cached_only_logs_requested_targets_as_skipped() async throws {
        try await withMockedDependencies {
            // Given
            // TargetA, TargetB, TargetC are in the scheme.
            // TargetB and TargetC are cached.
            // User passes --test-targets TargetA TargetB (not TargetC).
            // Only TargetB should appear in the "will be skipped" message.
            givenGenerator()
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.default)
            given(buildGraphInspector)
                .testableSchemes(graphTraverser: .any)
                .willReturn([])

            let projectPath = try temporaryPath().appending(component: "ProjectOne")
            let scheme = Scheme.test(
                name: "ProjectScheme",
                testAction: .test(
                    targets: [
                        .test(target: TargetReference(projectPath: projectPath, name: "TargetA")),
                    ]
                )
            )

            given(buildGraphInspector)
                .workspaceSchemes(graphTraverser: .any)
                .willReturn([scheme])
            given(buildGraphInspector)
                .testableTarget(
                    scheme: .any,
                    testPlan: .any,
                    testTargets: .any,
                    skipTestTargets: .any,
                    graphTraverser: .any,
                    action: .any
                )
                .willReturn(.test())

            var environment = MapperEnvironment()
            environment.initialGraph = .test(
                projects: [
                    projectPath: .test(
                        path: projectPath,
                        targets: [
                            .test(name: "TargetA", bundleId: "io.tuist.TargetA"),
                            .test(name: "TargetB", bundleId: "io.tuist.TargetB"),
                            .test(name: "TargetC", bundleId: "io.tuist.TargetC"),
                        ],
                        schemes: [
                            .test(
                                name: "ProjectScheme",
                                testAction: .test(
                                    targets: [
                                        .test(target: TargetReference(projectPath: projectPath, name: "TargetA")),
                                        .test(target: TargetReference(projectPath: projectPath, name: "TargetB")),
                                        .test(target: TargetReference(projectPath: projectPath, name: "TargetC")),
                                    ]
                                )
                            ),
                        ]
                    ),
                ]
            )
            environment.targetTestHashes = [
                projectPath: [
                    "TargetA": "hash-a",
                    "TargetB": "hash-b",
                    "TargetC": "hash-c",
                ],
            ]
            environment.targetTestCacheItems = [
                projectPath: [
                    "TargetB": .test(source: .local, cacheCategory: .selectiveTests),
                    "TargetC": .test(source: .remote, cacheCategory: .selectiveTests),
                ],
            ]
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (
                        path,
                        .test(
                            projects: [
                                projectPath: .test(
                                    path: projectPath,
                                    targets: [
                                        .test(name: "TargetA"),
                                    ],
                                    schemes: [scheme]
                                ),
                            ]
                        ),
                        environment
                    )
                }

            // When
            try await testRun(
                path: try temporaryPath(),
                testTargets: [
                    try TestIdentifier(string: "TargetA"),
                    try TestIdentifier(string: "TargetB"),
                ]
            )

            // Then
            XCTAssertEqual(testedSchemes, ["ProjectScheme"])
            // Only TargetB should be reported as skipped (it was requested and cached).
            // TargetC should NOT appear (it was cached but not requested).
            XCTAssertStandardOutput(
                pattern:
                "The following targets have not changed since the last successful run and will be skipped: TargetB"
            )
            XCTAssertStandardOutputNotContains("TargetC")
        }
    }

    func test_run_tests_when_part_is_cached_does_not_log_duplicate_messages() async throws {
        try await withMockedDependencies {
            // Given
            givenGenerator()
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.default)
            given(buildGraphInspector)
                .testableSchemes(graphTraverser: .any)
                .willReturn([])

            let projectPath = try temporaryPath().appending(component: "ProjectOne")
            let scheme = Scheme.test(
                name: "ProjectScheme",
                testAction: .test(
                    targets: [
                        .test(target: TargetReference(projectPath: projectPath, name: "TargetA")),
                    ]
                )
            )

            given(buildGraphInspector)
                .workspaceSchemes(graphTraverser: .any)
                .willReturn([scheme])
            given(buildGraphInspector)
                .testableTarget(
                    scheme: .any,
                    testPlan: .any,
                    testTargets: .any,
                    skipTestTargets: .any,
                    graphTraverser: .any,
                    action: .any
                )
                .willReturn(.test())

            var environment = MapperEnvironment()
            environment.initialGraph = .test(
                projects: [
                    projectPath: .test(
                        path: projectPath,
                        targets: [
                            .test(name: "TargetA", bundleId: "io.tuist.TargetA"),
                            .test(name: "TargetB", bundleId: "io.tuist.TargetB"),
                        ],
                        schemes: [
                            .test(
                                name: "ProjectScheme",
                                testAction: .test(
                                    targets: [
                                        .test(target: TargetReference(projectPath: projectPath, name: "TargetA")),
                                        .test(target: TargetReference(projectPath: projectPath, name: "TargetB")),
                                    ]
                                )
                            ),
                        ]
                    ),
                ]
            )
            environment.targetTestHashes = [
                projectPath: [
                    "TargetA": "hash-a",
                    "TargetB": "hash-b",
                ],
            ]
            environment.targetTestCacheItems = [
                projectPath: [
                    "TargetB": .test(source: .local, cacheCategory: .selectiveTests),
                ],
            ]
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (
                        path,
                        .test(
                            projects: [
                                projectPath: .test(
                                    path: projectPath,
                                    targets: [
                                        .test(name: "TargetA"),
                                    ],
                                    schemes: [scheme]
                                ),
                            ]
                        ),
                        environment
                    )
                }

            // When
            try await testRun(path: try temporaryPath())

            // Then — verify the "Testing" message appears exactly once (no duplicates)
            let standardOutput = Logger.testingLogHandler.collected[.info, <=]
            let searchString = "Testing the following targets: TargetA"
            let occurrences = standardOutput.components(separatedBy: searchString).count - 1
            XCTAssertEqual(
                occurrences, 1,
                "Expected 'Testing the following targets' to appear exactly once, but it appeared \(occurrences) times"
            )
        }
    }

    func test_run_tests_when_no_test_targets_filter_logs_all_cached_as_skipped() async throws {
        try await withMockedDependencies {
            // Given
            // No --test-targets passed. All cached targets in the scheme should be reported as skipped.
            givenGenerator()
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.default)
            given(buildGraphInspector)
                .testableSchemes(graphTraverser: .any)
                .willReturn([])

            let projectPath = try temporaryPath().appending(component: "ProjectOne")
            let scheme = Scheme.test(
                name: "ProjectScheme",
                testAction: .test(
                    targets: [
                        .test(target: TargetReference(projectPath: projectPath, name: "TargetA")),
                    ]
                )
            )

            given(buildGraphInspector)
                .workspaceSchemes(graphTraverser: .any)
                .willReturn([scheme])
            given(buildGraphInspector)
                .testableTarget(
                    scheme: .any,
                    testPlan: .any,
                    testTargets: .any,
                    skipTestTargets: .any,
                    graphTraverser: .any,
                    action: .any
                )
                .willReturn(.test())

            var environment = MapperEnvironment()
            environment.initialGraph = .test(
                projects: [
                    projectPath: .test(
                        path: projectPath,
                        targets: [
                            .test(name: "TargetA", bundleId: "io.tuist.TargetA"),
                            .test(name: "TargetB", bundleId: "io.tuist.TargetB"),
                            .test(name: "TargetC", bundleId: "io.tuist.TargetC"),
                        ],
                        schemes: [
                            .test(
                                name: "ProjectScheme",
                                testAction: .test(
                                    targets: [
                                        .test(target: TargetReference(projectPath: projectPath, name: "TargetA")),
                                        .test(target: TargetReference(projectPath: projectPath, name: "TargetB")),
                                        .test(target: TargetReference(projectPath: projectPath, name: "TargetC")),
                                    ]
                                )
                            ),
                        ]
                    ),
                ]
            )
            environment.targetTestHashes = [
                projectPath: [
                    "TargetA": "hash-a",
                    "TargetB": "hash-b",
                    "TargetC": "hash-c",
                ],
            ]
            environment.targetTestCacheItems = [
                projectPath: [
                    "TargetB": .test(source: .local, cacheCategory: .selectiveTests),
                    "TargetC": .test(source: .remote, cacheCategory: .selectiveTests),
                ],
            ]
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (
                        path,
                        .test(
                            projects: [
                                projectPath: .test(
                                    path: projectPath,
                                    targets: [
                                        .test(name: "TargetA"),
                                    ],
                                    schemes: [scheme]
                                ),
                            ]
                        ),
                        environment
                    )
                }

            // When — no testTargets filter
            try await testRun(path: try temporaryPath())

            // Then — both TargetB and TargetC should appear as skipped
            XCTAssertStandardOutput(
                pattern:
                "The following targets have not changed since the last successful run and will be skipped: TargetB, TargetC"
            )
            XCTAssertEqual(testedSchemes, ["ProjectScheme"])
        }
    }

    func test_run_tests_with_skipped_targets() async throws {
        // Given
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))
        given(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .value([]),
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .willReturn(generator)
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectSchemeOneTests"),
                ]
            )
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, .test(workspace: .test(schemes: [.test(name: "ProjectSchemeOneTests")])),
                    MapperEnvironment()
                )
            }

        // When
        try await testRun(
            schemeName: "ProjectSchemeOneTests",
            path: try temporaryPath(),
            skipTestTargets: [.init(target: "ProjectSchemeOneTests", class: "TestClass")]
        )

        // Then
        XCTAssertEqual(testedSchemes, ["ProjectSchemeOneTests"])
    }

    func test_run_excludes_only_whole_target_skips_from_generation() async throws {
        // Given
        givenGenerator()
        configLoader.reset()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "organization/project"))
        testCaseListService.reset()
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.muted))
            .willReturn([])
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.skipped))
            .willReturn([
                // A quarantined Swift Testing function outside a suite has a method but no class.
                try TestIdentifier(target: "ProjectSchemeOneTests", class: nil, method: "suitelessTest()"),
            ])
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectSchemeOneTests"),
                ]
            )
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, .test(workspace: .test(schemes: [.test(name: "ProjectSchemeOneTests")])),
                    MapperEnvironment()
                )
            }

        // When
        try await testRun(
            schemeName: "ProjectSchemeOneTests",
            path: try temporaryPath(),
            skipTestTargets: [.init(target: "SkippedTargetTests")]
        )

        // Then
        verify(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .value(["SkippedTargetTests"]),
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .called(1)
        XCTAssertEqual(testedSchemes, ["ProjectSchemeOneTests"])
    }

    func test_run_filters_test_targets_not_in_scheme() async throws {
        // Given
        // Scheme has only "TargetA" in its test action — "PrunedTarget" was removed by selective testing
        let projectPath = try temporaryPath().appending(component: "Project")
        let scheme = Scheme.test(
            name: "App-Workspace",
            testAction: .test(
                targets: [
                    .test(target: TargetReference(projectPath: projectPath, name: "TargetA")),
                ]
            )
        )

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))
        given(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .willReturn(generator)
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path,
                    .test(
                        projects: [
                            projectPath: .test(
                                path: projectPath,
                                targets: [.test(name: "TargetA")],
                                schemes: [scheme]
                            ),
                        ]
                    ),
                    MapperEnvironment()
                )
            }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([scheme])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(.test())

        var capturedTestTargets: [TestIdentifier]?
        xcodebuildController.reset()
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willProduce { _, scheme, _, _, _, _, _, _, _, _, testTargets, _, _, _ in
                capturedTestTargets = testTargets
                self.testedSchemes.append(scheme)
            }

        // When — user passes both TargetA (present) and PrunedTarget (not in scheme)
        try await testRun(
            path: try temporaryPath(),
            testTargets: [
                try .init(target: "TargetA", class: nil),
                try .init(target: "PrunedTarget", class: nil),
            ]
        )

        // Then — only TargetA should be passed to xcodebuild, PrunedTarget should be filtered out
        XCTAssertEqual(testedSchemes, ["App-Workspace"])
        XCTAssertEqual(capturedTestTargets, [try TestIdentifier(target: "TargetA", class: nil)])
    }

    func test_run_skips_xcodebuild_when_all_requested_test_targets_are_pruned_from_scheme() async throws {
        // Given
        let projectPath = try temporaryPath().appending(component: "Project")
        let scheme = Scheme.test(
            name: "App-Workspace",
            testAction: .test(
                targets: [
                    .test(target: TargetReference(projectPath: projectPath, name: "TargetA")),
                ]
            )
        )

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))
        given(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .willReturn(generator)
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path,
                    .test(
                        projects: [
                            projectPath: .test(
                                path: projectPath,
                                targets: [.test(name: "TargetA")],
                                schemes: [scheme]
                            ),
                        ]
                    ),
                    MapperEnvironment()
                )
            }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([scheme])

        // When
        try await testRun(
            path: try temporaryPath(),
            testTargets: [try .init(target: "PrunedTarget", class: nil)]
        )

        // Then
        XCTAssertEqual(testedSchemes, [])
    }

    func test_run_skips_xcodebuild_when_passthrough_skip_testing_removes_all_selective_targets() async throws {
        // Given — selective testing has filtered the graph so that only "SkippedTarget"
        // remains in the scheme. The user also passes `-skip-testing:SkippedTarget` as a
        // passthrough xcodebuild argument, which would leave xcodebuild with nothing to
        // test (exit code 2). tuist should short-circuit and NOT invoke xcodebuild.
        let projectPath = try temporaryPath().appending(component: "Project")
        let filteredScheme = Scheme.test(
            name: "App-Workspace",
            testAction: .test(
                targets: [
                    .test(target: TargetReference(projectPath: projectPath, name: "SkippedTarget")),
                ]
            )
        )
        let initialScheme = Scheme.test(
            name: "App-Workspace",
            testAction: .test(
                targets: [
                    .test(target: TargetReference(projectPath: projectPath, name: "CleanTarget")),
                    .test(target: TargetReference(projectPath: projectPath, name: "SkippedTarget")),
                ]
            )
        )

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))
        given(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .willReturn(generator)

        var environment = MapperEnvironment()
        environment.initialGraph = .test(
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [
                        .test(name: "CleanTarget", product: .unitTests, bundleId: "dev.tuist.Clean"),
                        .test(name: "SkippedTarget", product: .unitTests, bundleId: "dev.tuist.Skipped"),
                    ],
                    schemes: [initialScheme]
                ),
            ]
        )

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path,
                    .test(
                        projects: [
                            projectPath: .test(
                                path: projectPath,
                                targets: [
                                    .test(name: "SkippedTarget", product: .unitTests, bundleId: "dev.tuist.Skipped"),
                                ],
                                schemes: [filteredScheme]
                            ),
                        ]
                    ),
                    environment
                )
            }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([filteredScheme])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(.test())

        xcodebuildController.reset()
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willProduce { _, scheme, _, _, _, _, _, _, _, _, _, _, _, _ in
                self.testedSchemes.append(scheme)
            }

        // When
        try await testRun(
            path: try temporaryPath(),
            passthroughXcodeBuildArguments: ["-skip-testing:SkippedTarget"]
        )

        // Then — xcodebuild should NOT have been invoked (would otherwise exit 2).
        XCTAssertEmpty(testedSchemes)
    }

    func test_run_invokes_xcodebuild_when_passthrough_skip_testing_targets_a_class_within_remaining_target() async throws {
        // Given — selective testing has filtered the graph so only "TargetA" remains,
        // and the user passes `-skip-testing:TargetA/SomeClass` (a scoped skip). The
        // target still has tests to run, so xcodebuild should still be invoked.
        let projectPath = try temporaryPath().appending(component: "Project")
        let scheme = Scheme.test(
            name: "App-Workspace",
            testAction: .test(
                targets: [
                    .test(target: TargetReference(projectPath: projectPath, name: "TargetA")),
                ]
            )
        )

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))
        given(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .willReturn(generator)
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path,
                    .test(
                        projects: [
                            projectPath: .test(
                                path: projectPath,
                                targets: [.test(name: "TargetA", product: .unitTests)],
                                schemes: [scheme]
                            ),
                        ]
                    ),
                    MapperEnvironment()
                )
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([scheme])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(.test())

        // When
        try await testRun(
            path: try temporaryPath(),
            passthroughXcodeBuildArguments: ["-skip-testing:TargetA/SomeClass"]
        )

        // Then — xcodebuild SHOULD be invoked; a scoped skip does not remove the whole target.
        XCTAssertEqual(testedSchemes, ["App-Workspace"])
    }

    func test_run_tests_all_project_schemes_when_fails() async throws {
        // Given
        givenGenerator()
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectScheme"),
                ]
            )
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, .test(), MapperEnvironment())
            }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])
        xcodebuildController.reset()
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willProduce { _, scheme, _, _, _, _, _, _, _, _, _, _, _, _ in
                self.testedSchemes.append(scheme)
                throw NSError.test()
            }
        try await fileSystem.touch(
            testsCacheTemporaryDirectory.path.appending(component: "A")
        )
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When / Then
        do {
            try await testRun(
                path: try temporaryPath()
            )
            XCTFail("Should throw")
        } catch {}
        XCTAssertEqual(
            testedSchemes,
            [
                "ProjectScheme",
            ]
        )
    }

    func test_run_tests_when_no_project_schemes_present() async throws {
        try await withMockedDependencies {
            // Given
            givenGenerator()

            let graph: Graph = .test()
            var environment = MapperEnvironment()
            environment.initialGraph = graph
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (path, .test(), environment)
                }
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.test(project: .testGeneratedProject()))

            // When
            try await testRun(
                path: try temporaryPath()
            )

            // Then
            XCTAssertEmpty(testedSchemes)
            XCTAssertPrinterOutputContains("There are no tests to run, finishing early")
        }
    }

    func test_run_uses_resource_bundle_path() async throws {
        // Given
        givenGenerator()
        let expectedResourceBundlePath = try temporaryPath()
            .appending(component: "test")
        let xcresultPath = expectedResourceBundlePath.parentDirectory.appending(
            component: "bundle.xcresult"
        )
        try await fileSystem.makeDirectory(at: xcresultPath)
        try await fileSystem.createSymbolicLink(
            from: expectedResourceBundlePath,
            to: expectedResourceBundlePath.parentDirectory.appending(component: "bundle.xcresult")
        )
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, .test(), MapperEnvironment())
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectScheme"),
                ]
            )
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            path: try temporaryPath(),
            resultBundlePath: expectedResourceBundlePath
        )

        // Then
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .value(expectedResourceBundlePath),
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    func test_run_uses_resource_bundle_path_when_not_a_symlink() async throws {
        // Given
        givenGenerator()
        let xcresultPath = try temporaryPath().appending(component: "bundle.xcresult")
        try await fileSystem.makeDirectory(at: xcresultPath)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, .test(), MapperEnvironment())
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectScheme"),
                ]
            )

        // When
        try await testRun(
            path: try temporaryPath(),
            resultBundlePath: xcresultPath
        )

        // Then
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .value(xcresultPath),
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    func test_run_saves_resource_bundle_when_cloud_is_configured() async throws {
        // Given
        givenGenerator()
        configLoader.reset()
        let expectedResultBundlePath =
            try cacheDirectoriesProvider
                .cacheDirectory(for: .runs)
                .appending(components: "run-id", "\(Constants.resultBundleName).xcresult")

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, .test(), MapperEnvironment())
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectScheme"),
                ]
            )
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(
                .test(
                    fullHandle: "tuist/tuist"
                )
            )

        let runsCacheDirectory = try temporaryPath()
        given(cacheDirectoriesProvider)
            .cacheDirectory(for: .value(.runs))
            .willReturn(runsCacheDirectory)

        try await fileSystem.makeDirectory(at: runsCacheDirectory)

        // When
        try await testRun(
            runId: "run-id",
            path: try temporaryPath()
        )

        // Then
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .value(expectedResultBundlePath),
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    func test_run_uses_resource_bundle_path_with_given_scheme() async throws {
        // Given
        givenGenerator()
        let expectedResourceBundlePath = try temporaryPath()
            .appending(component: "test")
        let xcresultPath = expectedResourceBundlePath.parentDirectory.appending(
            component: "bundle.xcresult"
        )
        try await fileSystem.makeDirectory(at: xcresultPath)
        try await fileSystem.createSymbolicLink(
            from: expectedResourceBundlePath,
            to: expectedResourceBundlePath.parentDirectory.appending(component: "bundle.xcresult")
        )

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, .test(workspace: .test(schemes: [.test(name: "ProjectScheme2")])),
                    MapperEnvironment()
                )
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectScheme"),
                    Scheme.test(name: "ProjectScheme2"),
                ]
            )
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([])

        // When
        try await testRun(
            schemeName: "ProjectScheme2",
            path: try temporaryPath(),
            resultBundlePath: expectedResourceBundlePath
        )

        // Then
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .value(expectedResourceBundlePath),
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
        let existsResultBundlePathInCacheDirectory = try await fileSystem.exists(
            try cacheDirectoriesProvider
                .cacheDirectory(for: .runs)
                .appending(components: "run-id", "\(Constants.resultBundleName).xcresult"),
            isDirectory: true
        )
        XCTAssertTrue(existsResultBundlePathInCacheDirectory)
    }

    func test_run_passes_retry_count_as_argument() async throws {
        // Given
        givenGenerator()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.default)
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "TestScheme"),
                ]
            )
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectSchemeOne"),
                ]
            )
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, .test(workspace: .test(schemes: [.test(name: "ProjectSchemeOne")])),
                    MapperEnvironment()
                )
            }

        // When
        try await testRun(
            schemeName: "ProjectSchemeOne",
            path: try temporaryPath(),
            retryCount: 3
        )

        // Then
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .value(3),
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    func test_run_defaults_retry_count_to_zero() async throws {
        // Given
        givenGenerator()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "TestScheme"),
                ]
            )
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectSchemeOne"),
                ]
            )
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, .test(workspace: .test(schemes: [.test(name: "ProjectSchemeOne")])),
                    MapperEnvironment()
                )
            }

        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willReturn()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            schemeName: "ProjectSchemeOne",
            path: try temporaryPath()
        )

        // Then
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .value(0),
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    func test_run_test_plan_success() async throws {
        // Given
        givenGenerator()
        let testPlan = "TestPlan"
        let testPlanPath = try AbsolutePath(validating: "/testPlan/\(testPlan)")
        let projectPath = try temporaryPath().appending(component: "Project")
        let projectTestableSchemes = [
            Scheme.test(
                name: "TestScheme",
                testAction: .test(
                    targets: [
                        .test(
                            // This target's hash should _not_ be stored
                            // as only targets in the test plan were tested.
                            target: TargetReference(
                                projectPath: projectPath,
                                name: "TargetB"
                            )
                        ),
                    ],
                    testPlans: [
                        .init(
                            path: testPlanPath,
                            testTargets: [
                                .test(
                                    target: TargetReference(
                                        projectPath: projectPath,
                                        name: "TargetA"
                                    )
                                ),
                            ],
                            isDefault: true
                        ),
                    ]
                )
            ),
        ]

        let graph: Graph = .test(
            workspace: .test(
                schemes: [
                    Scheme.test(name: "App-Workspace"),
                ]
            ),
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [
                        .test(
                            name: "TargetA",
                            bundleId: "dev.tuist.TargetA"
                        ),
                        .test(
                            name: "TargetB",
                            bundleId: "dev.tuist.TargetB"
                        ),
                    ],
                    schemes: projectTestableSchemes
                ),
            ]
        )

        var environment = MapperEnvironment()
        environment.targetTestCacheItems = [
            projectPath: [
                "a": CacheItem.test(
                    name: "A"
                ),
                "b": CacheItem.test(
                    name: "B"
                ),
            ],
        ]
        environment.initialGraph = graph
        environment.targetTestHashes = [
            projectPath: [
                "TargetA": "hash-a",
                "TargetB": "hash-b",
            ],
        ]
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path,
                    graph,
                    environment
                )
            }

        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(projectTestableSchemes)
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .value(testPlan),
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willProduce { scheme, _, _, _, _, _ in
                GraphTarget.test(
                    target: Target.test(
                        name: scheme.name
                    )
                )
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath(),
            testPlanConfiguration: TestPlanConfiguration(testPlan: testPlan)
        )

        // Then
        XCTAssertEqual(testedSchemes, ["TestScheme"])
        verify(cacheStorage)
            .store(
                .value(
                    [
                        CacheStorableItem(name: "TargetA", hash: "hash-a"): [],
                    ]
                ),
                cacheCategory: .value(.selectiveTests)
            )
            .called(1)
        let selectiveTestingCacheItems = await runMetadataStorage.selectiveTestingCacheItems
        XCTAssertEqual(
            selectiveTestingCacheItems,
            [
                projectPath: [
                    "TargetA": .test(
                        name: "TargetA",
                        hash: "hash-a",
                        source: .miss,
                        cacheCategory: .selectiveTests
                    ),
                ],
            ]
        )
    }

    func test_run_test_plan_with_no_explicit_targets() async throws {
        // Given
        givenGenerator()
        let testPlan = "TestPlan"
        let testPlanPath = try AbsolutePath(validating: "/testPlan/\(testPlan)")
        let projectPath = try temporaryPath().appending(component: "Project")
        let projectTestableSchemes = [
            Scheme.test(
                name: "TestScheme",
                testAction: .test(
                    targets: [],
                    testPlans: [
                        .init(
                            path: testPlanPath,
                            testTargets: [
                                .test(
                                    target: TargetReference(
                                        projectPath: projectPath,
                                        name: "TargetA"
                                    )
                                ),
                            ],
                            isDefault: true
                        ),
                    ]
                )
            ),
        ]

        let graph: Graph = .test(
            workspace: .test(
                schemes: [
                    Scheme.test(name: "App-Workspace"),
                ]
            ),
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [
                        .test(
                            name: "TargetA",
                            bundleId: "dev.tuist.TargetA"
                        ),
                        .test(
                            name: "TargetB",
                            bundleId: "dev.tuist.TargetB"
                        ),
                    ],
                    schemes: projectTestableSchemes
                ),
            ]
        )

        var environment = MapperEnvironment()
        environment.targetTestCacheItems = [
            projectPath: [
                "a": CacheItem.test(
                    name: "A"
                ),
                "b": CacheItem.test(
                    name: "B"
                ),
            ],
        ]
        environment.initialGraph = graph
        environment.targetTestHashes = [
            projectPath: [
                "TargetA": "hash-a",
                "TargetB": "hash-b",
            ],
        ]
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path,
                    graph,
                    environment
                )
            }

        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(projectTestableSchemes)
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .value(testPlan),
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willProduce { scheme, _, _, _, _, _ in
                GraphTarget.test(
                    target: Target.test(
                        name: scheme.name
                    )
                )
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath(),
            testPlanConfiguration: TestPlanConfiguration(testPlan: testPlan)
        )

        // Then
        XCTAssertEqual(testedSchemes, ["TestScheme"])
        let selectiveTestingCacheItems = await runMetadataStorage.selectiveTestingCacheItems
        XCTAssertEqual(
            selectiveTestingCacheItems,
            [
                projectPath: [
                    "TargetA": .test(
                        name: "TargetA",
                        hash: "hash-a",
                        source: .miss
                    ),
                ],
            ]
        )
    }

    /// Builds a scheme whose test action contains `TargetA` (enabled) and `TargetB` (disabled),
    /// both carrying a selective-testing hash. `makeTestAction` decides how the two testables are
    /// attached so each test can pin a different branch of `testActionTargetReferences`.
    private func givenSchemeWithSkippedTestable(
        makeTestAction: (TestableTarget, TestableTarget) -> TestAction
    ) throws -> AbsolutePath {
        let projectPath = try temporaryPath().appending(component: "Project")
        let targetA = TestableTarget.test(
            target: TargetReference(projectPath: projectPath, name: "TargetA")
        )
        let targetB = TestableTarget.test(
            target: TargetReference(projectPath: projectPath, name: "TargetB"),
            skipped: true
        )
        let scheme = Scheme.test(name: "TestScheme", testAction: makeTestAction(targetA, targetB))

        let graph: Graph = .test(
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [
                        .test(name: "TargetA", bundleId: "dev.tuist.TargetA"),
                        .test(name: "TargetB", bundleId: "dev.tuist.TargetB"),
                    ],
                    schemes: [scheme]
                ),
            ]
        )

        var environment = MapperEnvironment()
        environment.initialGraph = graph
        environment.targetTestHashes = [
            projectPath: [
                "TargetA": "hash-a",
                "TargetB": "hash-b",
            ],
        ]

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in (path, graph, environment) }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([scheme])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willProduce { scheme, _, _, _, _, _ in
                GraphTarget.test(target: Target.test(name: scheme.name))
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        return projectPath
    }

    /// The disabled testable must be absent entirely — only `TargetA` may be reported, and it must
    /// be reported as a miss rather than silently dropped along with the skipped one.
    private func assertOnlyEnabledTargetReported(
        projectPath: AbsolutePath,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let selectiveTestingCacheItems = await runMetadataStorage.selectiveTestingCacheItems
        XCTAssertEqual(
            selectiveTestingCacheItems,
            [
                projectPath: [
                    "TargetA": .test(
                        name: "TargetA",
                        hash: "hash-a",
                        source: .miss
                    ),
                ],
            ],
            file: file,
            line: line
        )
    }

    /// A scheme testing `TargetA`, `TargetB` and `TargetC`, each carrying a selective-testing hash.
    private func givenSchemeWithThreeTestTargets() throws -> AbsolutePath {
        let projectPath = try temporaryPath().appending(component: "Project")
        let targetNames = ["TargetA", "TargetB", "TargetC"]
        let scheme = Scheme.test(
            name: "TestScheme",
            testAction: .test(
                targets: targetNames.map {
                    TestableTarget.test(target: TargetReference(projectPath: projectPath, name: $0))
                }
            )
        )
        let graph: Graph = .test(
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: targetNames.map { .test(name: $0, bundleId: "dev.tuist.\($0)") },
                    schemes: [scheme]
                ),
            ]
        )

        var environment = MapperEnvironment()
        environment.initialGraph = graph
        environment.targetTestHashes = [
            projectPath: [
                "TargetA": "hash-a",
                "TargetB": "hash-b",
                "TargetC": "hash-c",
            ],
        ]

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in (path, graph, environment) }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([scheme])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willProduce { scheme, _, _, _, _, _ in
                GraphTarget.test(target: Target.test(name: scheme.name))
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        return projectPath
    }

    private func selectiveTestingMiss(_ name: String, hash: String) -> CacheItem {
        .test(name: name, hash: hash, source: .miss, cacheCategory: .selectiveTests)
    }

    func test_run_with_test_targets_only_reports_requested_targets_selective_testing_metadata() async throws {
        // Given
        givenGenerator()
        let projectPath = try givenSchemeWithThreeTestTargets()

        // When
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath(),
            testTargets: [try TestIdentifier(string: "TargetA"), try TestIdentifier(string: "TargetB/SomeClass")]
        )

        // Then
        let selectiveTestingCacheItems = await runMetadataStorage.selectiveTestingCacheItems
        XCTAssertEqual(
            selectiveTestingCacheItems,
            [
                projectPath: [
                    "TargetA": selectiveTestingMiss("TargetA", hash: "hash-a"),
                    "TargetB": selectiveTestingMiss("TargetB", hash: "hash-b"),
                ],
            ]
        )
    }

    func test_run_with_skip_test_targets_does_not_report_skipped_targets_selective_testing_metadata() async throws {
        // Given
        givenGenerator()
        let projectPath = try givenSchemeWithThreeTestTargets()

        // When: a whole-target skip drops the target; skipping a single class, or a test function outside a
        // suite (as a quarantined Swift Testing test is), still runs the rest of it.
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath(),
            skipTestTargets: [
                try TestIdentifier(string: "TargetB"),
                try TestIdentifier(string: "TargetC/SomeClass"),
                try TestIdentifier(target: "TargetA", class: nil, method: "topLevelTest"),
            ]
        )

        // Then
        let selectiveTestingCacheItems = await runMetadataStorage.selectiveTestingCacheItems
        XCTAssertEqual(
            selectiveTestingCacheItems,
            [
                projectPath: [
                    "TargetA": selectiveTestingMiss("TargetA", hash: "hash-a"),
                    "TargetC": selectiveTestingMiss("TargetC", hash: "hash-c"),
                ],
            ]
        )
    }

    func test_run_with_passthrough_test_filters_only_reports_selected_targets_selective_testing_metadata() async throws {
        // Given
        givenGenerator()
        let projectPath = try givenSchemeWithThreeTestTargets()

        // When
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath(),
            passthroughXcodeBuildArguments: [
                "-only-testing:TargetA",
                "-only-testing:TargetB",
                "-skip-testing", "TargetB",
            ]
        )

        // Then
        let selectiveTestingCacheItems = await runMetadataStorage.selectiveTestingCacheItems
        XCTAssertEqual(
            selectiveTestingCacheItems,
            [
                projectPath: [
                    "TargetA": selectiveTestingMiss("TargetA", hash: "hash-a"),
                ],
            ]
        )
    }

    func test_run_without_target_filters_reports_every_scheme_test_target_selective_testing_metadata() async throws {
        // Given
        givenGenerator()
        let projectPath = try givenSchemeWithThreeTestTargets()

        // When
        try await testRun(schemeName: "TestScheme", path: try temporaryPath())

        // Then
        let selectiveTestingCacheItems = await runMetadataStorage.selectiveTestingCacheItems
        XCTAssertEqual(
            selectiveTestingCacheItems,
            [
                projectPath: [
                    "TargetA": selectiveTestingMiss("TargetA", hash: "hash-a"),
                    "TargetB": selectiveTestingMiss("TargetB", hash: "hash-b"),
                    "TargetC": selectiveTestingMiss("TargetC", hash: "hash-c"),
                ],
            ]
        )
    }

    func test_run_test_plan_does_not_report_skipped_targets_as_selective_testing_misses() async throws {
        // Given
        givenGenerator()
        let testPlanPath = try AbsolutePath(validating: "/testPlan/TestPlan")
        let projectPath = try givenSchemeWithSkippedTestable { targetA, targetB in
            .test(
                targets: [],
                testPlans: [.init(path: testPlanPath, testTargets: [targetA, targetB], isDefault: true)]
            )
        }

        // When: naming the plan exercises the named-plan branch.
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath(),
            testPlanConfiguration: TestPlanConfiguration(testPlan: "TestPlan")
        )

        // Then
        XCTAssertEqual(testedSchemes, ["TestScheme"])
        await assertOnlyEnabledTargetReported(projectPath: projectPath)
    }

    func test_run_default_test_plan_does_not_report_skipped_targets_as_selective_testing_misses() async throws {
        // Given
        givenGenerator()
        let testPlanPath = try AbsolutePath(validating: "/testPlan/TestPlan")
        let projectPath = try givenSchemeWithSkippedTestable { targetA, targetB in
            .test(
                targets: [],
                testPlans: [.init(path: testPlanPath, testTargets: [targetA, targetB], isDefault: true)]
            )
        }

        // When: testing without naming a plan falls through to the default-plan branch, which is
        // what plain `tuist test MyScheme` hits.
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath()
        )

        // Then
        XCTAssertEqual(testedSchemes, ["TestScheme"])
        await assertOnlyEnabledTargetReported(projectPath: projectPath)
    }

    func test_build_scheme_with_test_plans_does_not_report_skipped_targets_as_selective_testing_misses() async throws {
        // Given
        givenGenerator()
        let testPlanPath = try AbsolutePath(validating: "/testPlan/TestPlan")
        let projectPath = try givenSchemeWithSkippedTestable { targetA, targetB in
            .test(
                targets: [],
                testPlans: [.init(path: testPlanPath, testTargets: [targetA, targetB], isDefault: true)]
            )
        }

        // When: building without naming a plan exercises the branch that flattens every plan.
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath(),
            action: .build
        )

        // Then: the scheme must still be built — dropping the skipped target must not drop the
        // whole scheme, which is the failure mode this filter is meant to avoid.
        XCTAssertEqual(testedSchemes, ["TestScheme"])
        await assertOnlyEnabledTargetReported(projectPath: projectPath)
    }

    func test_run_scheme_without_test_plans_does_not_report_skipped_targets_as_selective_testing_misses() async throws {
        // Given
        givenGenerator()
        let projectPath = try givenSchemeWithSkippedTestable { targetA, targetB in
            .test(targets: [targetA, targetB], testPlans: nil)
        }

        // When: a scheme with no test plans falls through to the test-action targets branch.
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath()
        )

        // Then
        XCTAssertEqual(testedSchemes, ["TestScheme"])
        await assertOnlyEnabledTargetReported(projectPath: projectPath)
    }

    func test_build_scheme_with_test_plans_and_no_explicit_targets() async throws {
        // Given
        givenGenerator()
        let testPlan = "TestPlan1"
        let testPlan2 = "TestPlan2"
        let testPlanPath = try AbsolutePath(validating: "/testPlan/\(testPlan)")
        let testPlan2Path = try AbsolutePath(validating: "/testPlan/\(testPlan2)")
        let projectPath = try temporaryPath().appending(component: "Project")
        let projectTestableSchemes = [
            Scheme.test(
                name: "TestScheme",
                testAction: .test(
                    targets: [],
                    testPlans: [
                        .init(
                            path: testPlanPath,
                            testTargets: [
                                .test(
                                    target: TargetReference(
                                        projectPath: projectPath,
                                        name: "TargetA"
                                    )
                                ),
                            ],
                            isDefault: true
                        ),
                        .init(
                            path: testPlan2Path,
                            testTargets: [
                                .test(
                                    target: TargetReference(
                                        projectPath: projectPath,
                                        name: "TargetB"
                                    )
                                ),
                            ],
                            isDefault: true
                        ),
                    ]
                )
            ),
        ]

        let graph: Graph = .test(
            workspace: .test(
                schemes: [
                    Scheme.test(name: "App-Workspace"),
                ]
            ),
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [
                        .test(
                            name: "TargetA",
                            bundleId: "dev.tuist.TargetA"
                        ),
                        .test(
                            name: "TargetB",
                            bundleId: "dev.tuist.TargetB"
                        ),
                    ],
                    schemes: projectTestableSchemes
                ),
            ]
        )

        var environment = MapperEnvironment()
        environment.targetTestCacheItems = [
            projectPath: [
                "a": CacheItem.test(
                    name: "A"
                ),
                "b": CacheItem.test(
                    name: "B"
                ),
            ],
        ]
        environment.initialGraph = graph
        environment.targetTestHashes = [
            projectPath: [
                "TargetA": "hash-a",
                "TargetB": "hash-b",
            ],
        ]
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path,
                    graph,
                    environment
                )
            }

        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(projectTestableSchemes)
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willProduce { scheme, _, _, _, _, _ in
                GraphTarget.test(
                    target: Target.test(
                        name: scheme.name
                    )
                )
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            schemeName: "TestScheme",
            path: try temporaryPath(),
            action: .build
        )

        // Then
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .value("TestScheme"),
                clean: .any,
                destination: .any,
                action: .value(.build),
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    func test_run_test_plan_failure() async throws {
        // Given
        givenGenerator()
        let testPlan = "TestPlan"
        let testPlanPath = try AbsolutePath(validating: "/testPlan/\(testPlan)")
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "App-Workspace"),
                    Scheme.test(
                        name: "TestScheme",
                        testAction: .test(
                            testPlans: [.init(path: testPlanPath, testTargets: [], isDefault: true)]
                        )
                    ),
                ]
            )
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(
                [
                    Scheme.test(name: "ProjectSchemeOne"),
                ]
            )
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, .test(workspace: .test(schemes: [.test(name: "TestScheme")])),
                    MapperEnvironment()
                )
            }
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willReturn(())
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        let notDefinedTestPlan = "NotDefined"
        do {
            // When
            try await testRun(
                schemeName: "TestScheme",
                path: try temporaryPath(),
                testPlanConfiguration: TestPlanConfiguration(testPlan: notDefinedTestPlan)
            )
        } catch let TestServiceError.testPlanNotFound(_, passedTestPlan, existing) {
            // Then
            XCTAssertEqual(passedTestPlan, notDefinedTestPlan)
            XCTAssertEqual(existing, [testPlan])
        } catch {
            throw error
        }
    }

    func test_run_logsWarningWhenInspectResultBundleFails() async throws {
        try await withMockedDependencies {
            // Given
            givenGenerator()
            given(buildGraphInspector)
                .workspaceSchemes(graphTraverser: .any)
                .willReturn(
                    [
                        Scheme.test(name: "ProjectScheme"),
                    ]
                )
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (path, .test(), MapperEnvironment())
                }

            let resultBundlePath = try temporaryPath().appending(component: "test.xcresult")
            try await fileSystem.makeDirectory(at: resultBundlePath)

            configLoader.reset()
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(
                    .test(
                        project: .testGeneratedProject(),
                        fullHandle: "tuist/tuist",
                        url: URL(string: "https://example.com")!
                    )
                )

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

            uploadResultBundleService.reset()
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
            try await testRun(
                path: try temporaryPath(),
                resultBundlePath: resultBundlePath
            )

            // Then
            XCTAssertEqual(testedSchemes, ["ProjectScheme"])
            let warnings = AlertController.current.warnings()
            XCTAssertEqual(warnings.count, 1)
            XCTAssertTrue(warnings.first?.message.plain().contains("Failed to upload test results") == true)
        }
    }

    func test_run_recordsThePassthroughTestFiltersAsTheCallersSelection() async throws {
        try await withMockedDependencies {
            // Given
            givenGenerator()
            given(buildGraphInspector)
                .workspaceSchemes(graphTraverser: .any)
                .willReturn([Scheme.test(name: "ProjectScheme")])
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (path, .test(), MapperEnvironment())
                }

            let resultBundlePath = try temporaryPath().appending(component: "test.xcresult")
            try await fileSystem.makeDirectory(at: resultBundlePath)

            configLoader.reset()
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(
                    .test(
                        project: .testGeneratedProject(),
                        fullHandle: "tuist/tuist",
                        url: URL(string: "https://example.com")!
                    )
                )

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

            // When
            try await testRun(
                path: try temporaryPath(),
                resultBundlePath: resultBundlePath,
                skipTestTargets: [try TestIdentifier(string: "AppTests/SlowTests")],
                passthroughXcodeBuildArguments: [
                    "-only-testing:AppTests", "-skip-testing", "AppTests/FlakyTests", "-skip-testing:AppTests/SlowTests",
                ]
            )

            // Then
            verify(uploadResultBundleService)
                .uploadTestSummary(
                    testSummary: .any,
                    resultBundlePath: .any,
                    projectDerivedDataDirectory: .any,
                    config: .any,
                    shardPlanId: .any,
                    shardIndex: .any,
                    onlyTestIdentifiers: .value(["AppTests"]),
                    skipTestIdentifiers: .value(["AppTests/SlowTests", "AppTests/FlakyTests"]),
                    stressNewTests: .any
                )
                .called(1)
        }
    }

    func test_run_fetches_quarantined_tests_and_runs_them() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        let fullHandle = "organization/project"

        configLoader.reset()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: fullHandle))

        testCaseListService.reset()
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.muted))
            .willReturn([
                try TestIdentifier(target: "AppTests", class: "QuarantinedSuite", method: "testQuarantined()"),
                try TestIdentifier(target: "CoreTests", class: nil, method: "testAnotherQuarantined()"),
            ])
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.skipped))
            .willReturn([])
        testQuarantineService.reset()
        given(testQuarantineService)
            .markQuarantinedTests(testSummary: .any, quarantinedTests: .any)
            .willProduce { summary, _ in summary }
        given(testQuarantineService)
            .onlyQuarantinedTestsFailed(testSummary: .any)
            .willReturn(false)

        buildGraphInspector.reset()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([Scheme.test(name: "ProjectScheme")])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([Scheme.test(name: "ProjectScheme")])
        given(buildGraphInspector)
            .buildArguments(project: .any, target: .any, configuration: .any, skipSigning: .any)
            .willReturn([])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any, testPlan: .any, testTargets: .any, skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(.test())

        given(generator)
            .generateWithGraph(path: .value(path), options: .any)
            .willProduce { path, _ in
                (path, .test(workspace: .test(schemes: [.test(name: "ProjectScheme")])), MapperEnvironment())
            }

        xcodebuildController.reset()
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willReturn(())

        // When
        try await testRun(path: path)

        // Then - quarantined tests are NOT skipped, they run normally
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .value([]),
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    func test_run_recordsTheCallersSkipsWithoutTheSkippedQuarantinedTests() async throws {
        try await withMockedDependencies {
            // Given
            givenGenerator()
            given(buildGraphInspector)
                .workspaceSchemes(graphTraverser: .any)
                .willReturn([Scheme.test(name: "ProjectScheme")])
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willProduce { path, _ in
                    (path, .test(), MapperEnvironment())
                }

            let resultBundlePath = try temporaryPath().appending(component: "test.xcresult")
            try await fileSystem.makeDirectory(at: resultBundlePath)

            configLoader.reset()
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(
                    .test(
                        project: .testGeneratedProject(),
                        fullHandle: "tuist/tuist",
                        url: URL(string: "https://example.com")!
                    )
                )

            testCaseListService.reset()
            given(testCaseListService)
                .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.muted))
                .willReturn([])
            given(testCaseListService)
                .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.skipped))
                .willReturn([try TestIdentifier(target: "AppTests", class: "FlakyTests", method: "testFlaky()")])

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

            // When
            try await testRun(
                path: try temporaryPath(),
                resultBundlePath: resultBundlePath,
                skipTestTargets: [try TestIdentifier(string: "AppTests/SlowTests")]
            )

            // Then
            verify(uploadResultBundleService)
                .uploadTestSummary(
                    testSummary: .any,
                    resultBundlePath: .any,
                    projectDerivedDataDirectory: .any,
                    config: .any,
                    shardPlanId: .any,
                    shardIndex: .any,
                    onlyTestIdentifiers: .value([]),
                    skipTestIdentifiers: .value(["AppTests/SlowTests"]),
                    stressNewTests: .any
                )
                .called(1)
        }
    }

    func test_run_passes_skipped_quarantined_tests_as_skip_testing() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        let fullHandle = "organization/project"

        configLoader.reset()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: fullHandle))

        let skippedIdentifier = try TestIdentifier(
            target: "CoreTests",
            class: "SlowSuite",
            method: "testSuperSlow()"
        )

        testCaseListService.reset()
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.muted))
            .willReturn([
                try TestIdentifier(target: "AppTests", class: "FlakySuite", method: "testFlaky()"),
            ])
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.skipped))
            .willReturn([skippedIdentifier])
        testQuarantineService.reset()
        given(testQuarantineService)
            .markQuarantinedTests(testSummary: .any, quarantinedTests: .any)
            .willProduce { summary, _ in summary }
        given(testQuarantineService)
            .onlyQuarantinedTestsFailed(testSummary: .any)
            .willReturn(false)

        buildGraphInspector.reset()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([Scheme.test(name: "ProjectScheme")])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([Scheme.test(name: "ProjectScheme")])
        given(buildGraphInspector)
            .buildArguments(project: .any, target: .any, configuration: .any, skipSigning: .any)
            .willReturn([])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any, testPlan: .any, testTargets: .any, skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(.test())

        given(generator)
            .generateWithGraph(path: .value(path), options: .any)
            .willProduce { path, _ in
                (path, .test(workspace: .test(schemes: [.test(name: "ProjectScheme")])), MapperEnvironment())
            }

        xcodebuildController.reset()
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willReturn(())

        // When
        try await testRun(path: path)

        // Then — skipped quarantined tests land in skipTestTargets; muted ones don't.
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .value([skippedIdentifier]),
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    func test_run_does_not_fetch_quarantined_tests_when_skipQuarantine_is_true() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        let fullHandle = "organization/project"

        configLoader.reset()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: fullHandle))

        buildGraphInspector.reset()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([Scheme.test(name: "ProjectScheme")])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([Scheme.test(name: "ProjectScheme")])
        given(buildGraphInspector)
            .buildArguments(project: .any, target: .any, configuration: .any, skipSigning: .any)
            .willReturn([])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any, testPlan: .any, testTargets: .any, skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(.test())

        given(generator)
            .generateWithGraph(path: .value(path), options: .any)
            .willProduce { path, _ in
                (path, .test(workspace: .test(schemes: [.test(name: "ProjectScheme")])), MapperEnvironment())
            }

        xcodebuildController.reset()
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willReturn(())

        // When
        try await testRun(path: path, skipQuarantine: true)

        // Then — `--skip-quarantine` short-circuits the fetch entirely.
        verify(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .any)
            .called(0)
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .value([]),
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    func test_run_does_not_fetch_quarantined_tests_when_fullHandle_is_nil() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()

        configLoader.reset()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: nil))

        buildGraphInspector.reset()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([Scheme.test(name: "ProjectScheme")])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([Scheme.test(name: "ProjectScheme")])
        given(buildGraphInspector)
            .buildArguments(project: .any, target: .any, configuration: .any, skipSigning: .any)
            .willReturn([])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any, testPlan: .any, testTargets: .any, skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(.test())

        given(generator)
            .generateWithGraph(path: .value(path), options: .any)
            .willProduce { path, _ in
                (path, .test(workspace: .test(schemes: [.test(name: "ProjectScheme")])), MapperEnvironment())
            }

        xcodebuildController.reset()
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willReturn(())

        // When
        try await testRun(path: path)

        // Then — fullHandle is nil so the fetch is skipped entirely.
        verify(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .any)
            .called(0)
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .value([]),
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    func test_run_logs_warning_when_fetching_quarantined_tests_fails() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        let fullHandle = "organization/project"

        configLoader.reset()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: fullHandle))

        testCaseListService.reset()
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .any)
            .willReturn([])
        testQuarantineService.reset()
        given(testQuarantineService)
            .markQuarantinedTests(testSummary: .any, quarantinedTests: .any)
            .willProduce { summary, _ in summary }
        given(testQuarantineService)
            .onlyQuarantinedTestsFailed(testSummary: .any)
            .willReturn(false)

        buildGraphInspector.reset()
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([Scheme.test(name: "ProjectScheme")])
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([Scheme.test(name: "ProjectScheme")])
        given(buildGraphInspector)
            .buildArguments(project: .any, target: .any, configuration: .any, skipSigning: .any)
            .willReturn([])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any, testPlan: .any, testTargets: .any, skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(.test())

        given(generator)
            .generateWithGraph(path: .value(path), options: .any)
            .willProduce { path, _ in
                (path, .test(workspace: .test(schemes: [.test(name: "ProjectScheme")])), MapperEnvironment())
            }

        xcodebuildController.reset()
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willReturn(())

        // When
        try await testRun(path: path)

        // Then
        verify(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .value([]),
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .called(1)
    }

    private enum EmptyTestScheme {
        case removed, noTargets, noTestPlans, workspaceRemoved
    }

    private func givenSkippedTestsGraph(emptyScheme: EmptyTestScheme, path: AbsolutePath, selectsByCoverage: Bool = false) {
        let testingGenerator = selectsByCoverage
            ? HashSkippedTestImpactGenerator(generator: generator, skippedModules: ["AppTests"])
            : nil
        givenGenerator(testingGenerator)
        let target = Target.test(name: "AppTests", product: .unitTests)
        let testableTarget = TestableTarget.test(target: TargetReference(projectPath: path, name: target.name))
        let initialScheme = Scheme.test(
            name: "ProjectSchemeOne",
            testAction: .test(
                targets: [testableTarget],
                testPlans: emptyScheme == .noTestPlans ? [
                    TestPlan(
                        path: path.appending(component: "Tests.xctestplan"),
                        testTargets: [testableTarget],
                        isDefault: true
                    ),
                ] : nil
            )
        )
        var mapperEnvironment = MapperEnvironment()
        mapperEnvironment.initialGraph = .test(
            workspace: .test(schemes: emptyScheme == .workspaceRemoved ? [initialScheme] : []),
            projects: [path: .test(path: path, targets: [target], schemes: [initialScheme])]
        )
        mapperEnvironment.targetTestHashes = [path: [target.name: "hash-app-tests"]]
        mapperEnvironment.targetTestCacheItems = [
            path: [target.name: .test(
                name: target.name,
                hash: "hash-app-tests",
                source: .remote,
                cacheCategory: .selectiveTests
            )],
        ]
        let schemes: [Scheme] = switch emptyScheme {
        case .removed, .workspaceRemoved: []
        case .noTargets: [.test(name: "ProjectSchemeOne", testAction: .test(targets: []))]
        case .noTestPlans: [.test(name: "ProjectSchemeOne", testAction: .test(targets: [], testPlans: []))]
        }
        let graph = Graph.test(projects: [path: .test(path: path, targets: [], schemes: schemes)])
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willReturn((path, graph, mapperEnvironment))
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willProduce { $0.workspace.schemes }
    }

    // swiftlint:disable:next function_body_length
    private func assertSkippedTestReport(
        emptyScheme: EmptyTestScheme,
        action: XcodeBuildTestAction = .test,
        shardTotal: Int? = nil,
        fullHandle: String? = "tuist/tuist",
        testImpactRunID: String? = nil
    ) async throws {
        try await withMockedDependencies {
            let path = try temporaryPath()
            givenSkippedTestsGraph(emptyScheme: emptyScheme, path: path, selectsByCoverage: testImpactRunID != nil)
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.test(
                    project: .testGeneratedProject(),
                    fullHandle: fullHandle,
                    testInsights: testImpactRunID == nil
                        ? .init()
                        : .init(coverage: .init(upload: true), selectiveTesting: .init(strategy: .coverage, local: true))
                ))
            gitController.reset()
            given(gitController)
                .isInGitRepository(workingDirectory: .any)
                .willReturn(true)
            given(gitController)
                .topLevelGitDirectory(workingDirectory: .any)
                .willReturn(path)
            given(gitController)
                .gitInfo(workingDirectory: .any)
                .willReturn(.test(ref: "refs/pull/12862/merge", sha: "current-commit"))
            given(xcodebuildController)
                .version()
                .willReturn(nil)
            if let testImpactRunID {
                given(gitController)
                    .checkedOutCommit(workingDirectory: .any)
                    .willReturn(GitCheckedOutCommit(sha: "current-commit", parentSHAs: ["parent"]))
                given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
                given(resolveTestImpactBaselineService)
                    .resolveTestImpactBaseline(
                        fullHandle: .any, serverURL: .any, commitSHA: .any, parentSHAs: .any, ancestorSHAs: .any,
                        platform: .any, scheme: .any, testPlan: .any, destination: .any
                    )
                    .willReturn(.baseline(sha: "parent", diffCached: true))
                given(createTestImpactRunService)
                    .createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
                    .willReturn(.selected(TestImpactSelection(
                        runID: testImpactRunID,
                        requested: 0,
                        selected: 0,
                        skipped: 0,
                        skippedTests: []
                    )))
            }

            var uploadedReports = 0
            given(createTestService)
                .createTest(
                    fullHandle: .any, serverURL: .any, id: .any, testSummary: .any,
                    buildRunId: .any, gitBranch: .any, gitCommitSHA: .any, gitRef: .any,
                    gitRemoteURLOrigin: .any, isCI: .any, modelIdentifier: .any,
                    macOSVersion: .any, xcodeVersion: .any, ciRunId: .any,
                    ciProjectHandle: .any, ciHost: .any, ciProvider: .any,
                    shardPlanId: .any, shardIndex: .any, onlyTestIdentifiers: .any, skipTestIdentifiers: .any,
                    stressNewTests: .any,
                    gitHistory: .any,
                    coverage: .any,
                    coverageEnabled: .any,
                    testImpactRunId: .any
                )
                .willProduce { _, _, _, summary, _, _, commit, ref, _, _, _, _, _, _, _, _, _, planId, shardIndex, _, _, _, _, _, _, impactRunId in
                    uploadedReports += 1
                    XCTAssertEqual(impactRunId, testImpactRunID)
                    XCTAssertEqual(summary.testPlanName, "ProjectSchemeOne")
                    XCTAssertEqual(summary.status, .passed)
                    self.XCTAssertEmpty(summary.testModules)
                    XCTAssertEqual(commit, "current-commit")
                    XCTAssertEqual(ref, "refs/pull/12862/merge")
                    XCTAssertNil(planId)
                    XCTAssertNil(shardIndex)
                    return .init(
                        duration: 0, id: "skipped-test-id", project_id: 1, test_case_runs: [],
                        _type: .test, url: "https://tuist.dev/tuist/tuist/tests/test-runs/skipped-test-id"
                    )
                }

            try await testRun(
                schemeName: emptyScheme == .workspaceRemoved ? nil : "ProjectSchemeOne",
                path: path,
                action: action,
                testPlanConfiguration: emptyScheme == .noTestPlans ? TestPlanConfiguration(testPlan: "Tests") : nil,
                skipQuarantine: true,
                shardTotal: shardTotal,
                mode: .remote
            )

            let shouldUpload = fullHandle != nil && (action != .build || shardTotal != nil)
            XCTAssertEqual(uploadedReports, shouldUpload ? 1 : 0)
            let testRunId = await runMetadataStorage.testRunId
            XCTAssertEqual(testRunId, shouldUpload ? "skipped-test-id" : nil)
            let testRunReports = await runMetadataStorage.testRunReports
            XCTAssertEqual(
                testRunReports,
                shouldUpload ? [
                    RunReportTestRun(
                        scheme: "ProjectSchemeOne",
                        totalTests: 0,
                        skippedTests: 0,
                        failedTestNames: [],
                        ranTestModules: 0,
                        skippedTestModules: 1
                    ),
                ] : []
            )
            XCTAssertEmpty(testedSchemes)
            verify(shardMatrixOutputService)
                .output(.matching { $0.shard_count == 0 && $0.shards.isEmpty })
                .called(shardTotal != nil ? 1 : 0)
            verify(createTestImpactRunService)
                .createTestImpactRun(
                    fullHandle: .any,
                    serverURL: .any,
                    request: .matching { $0.modules.isEmpty && $0.skippedModules == ["AppTests"] }
                )
                .called(testImpactRunID != nil ? 1 : 0)
            XCTAssertStandardOutputNotContains("Coverage-based test selection")

            let log = switch emptyScheme {
            case .removed, .noTargets: "The scheme ProjectSchemeOne's test action has no tests to run, finishing early."
            case .noTestPlans: "The scheme ProjectSchemeOne's test action has no test plans to run, finishing early."
            case .workspaceRemoved: "There are no tests to run, finishing early"
            }
            XCTAssertStandardOutput(pattern: log)
        }
    }

    private func givenGenerator(_ testingGenerator: Generating? = nil) {
        given(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .willReturn(testingGenerator ?? generator)
    }

    private struct ShardPlanBuildFixture {
        let path: AbsolutePath
        let testProductsPath: AbsolutePath
    }

    func test_run_testWithoutBuilding_skipsGeneration_whenSelectiveTestingGraphExists() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)

        let selectiveTestingGraph = SelectiveTestingGraph(
            testTargetHashes: ["MyTests": "abc123"]
        )
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        let data = try JSONEncoder().encode(selectiveTestingGraph)
        try data.write(to: graphPath.url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
            )
        }

        // Then — generator should NOT have been called
        verify(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .called(0)

        // xcodebuild test-without-building should have been called
        verify(xcodebuildController)
            .run(arguments: .any)
            .called(1)
    }

    /// Regression: `tuist test --without-building --selective-testing -- -xctestrun <path>` used to
    /// fall through to project generation, which requires the SPM graph to be fully resolved. On CI
    /// jobs that consume a pre-built xctestrun cache without running package resolution, that raised
    /// `Couldn't find target`. If a `selective-testing-graph.json` sits next to the xctestrun file,
    /// reuse the same fast path used for `.xctestproducts` bundles and skip generation entirely.
    func test_run_testWithoutBuilding_skipsGeneration_whenSelectiveTestingGraphExistsNextToXctestrun() async throws {
        // Given
        let path = try temporaryPath()
        let buildProductsPath = path.appending(components: "Build", "Products")
        try await fileSystem.makeDirectory(at: buildProductsPath)

        let xctestrunPath = buildProductsPath.appending(component: "MyApp_iphonesimulator.xctestrun")
        try Data().write(to: xctestrunPath.url)

        let selectiveTestingGraph = SelectiveTestingGraph(
            testTargetHashes: ["MyTests": "abc123"]
        )
        let graphPath = buildProductsPath.appending(component: SelectiveTestingGraph.fileName)
        try JSONEncoder().encode(selectiveTestingGraph).write(to: graphPath.url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                passthroughXcodeBuildArguments: ["-xctestrun", xctestrunPath.pathString]
            )
        }

        // Then — generator must NOT be called; the sibling graph is enough to skip regeneration.
        verify(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .called(0)

        verify(xcodebuildController)
            .run(arguments: .any)
            .called(1)
    }

    func test_run_testWithoutBuilding_fallsBackToGeneration_whenXctestrunHasNoSelectiveTestingGraphSibling() async throws {
        // Given — the xctestrun is present but no `selective-testing-graph.json` next to it. Tuist
        // must fall back to generating the project so selective testing has a graph to hash against.
        givenGenerator()
        let path = try temporaryPath()
        let buildProductsPath = path.appending(components: "Build", "Products")
        try await fileSystem.makeDirectory(at: buildProductsPath)

        let xctestrunPath = buildProductsPath.appending(component: "MyApp_iphonesimulator.xctestrun")
        try Data().write(to: xctestrunPath.url)

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, .test(workspace: .test(schemes: [.test(name: "TestScheme")])),
                    MapperEnvironment()
                )
            }
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([.test(name: "TestScheme")])

        // When
        try await testRun(
            path: path,
            action: .testWithoutBuilding,
            passthroughXcodeBuildArguments: ["-xctestrun", xctestrunPath.pathString]
        )

        // Then
        verify(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .called(1)
    }

    func test_run_testWithoutBuilding_fromBundle_routesSelectiveTestHashesToLocalStorage_whenNoUpload() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)

        let selectiveTestingGraph = SelectiveTestingGraph(
            testTargetHashes: ["MyTests": "abc123"]
        )
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        try JSONEncoder().encode(selectiveTestingGraph).write(to: graphPath.url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())

        xcResultService.reset()
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(
                TestSummary(
                    testPlanName: nil,
                    status: .passed,
                    duration: nil,
                    testModules: [
                        TestModule(
                            name: "MyTests",
                            status: .passed,
                            duration: 0,
                            testSuites: [],
                            testCases: [
                                TestCase(
                                    name: "testExample",
                                    testSuite: nil,
                                    module: "MyTests",
                                    duration: nil,
                                    status: .passed,
                                    failures: []
                                ),
                            ]
                        ),
                    ]
                )
            )
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))

        let localCacheStorage = MockCacheStoring()
        given(cacheStorageFactory)
            .cacheLocalStorage()
            .willReturn(localCacheStorage)
        given(localCacheStorage)
            .store(.any, cacheCategory: .any)
            .willReturn([])

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                noUpload: true,
                path: path,
                action: .testWithoutBuilding,
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
            )
        }

        // Then — hashes stored to the local cache, never the remote cache
        verify(localCacheStorage)
            .store(
                .value([CacheStorableItem(name: "MyTests", hash: "abc123"): []]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(1)
        verify(cacheStorage)
            .store(.any, cacheCategory: .any)
            .called(0)
    }

    func test_run_testWithoutBuilding_fromBundle_doesNotStoreHashesOfTargetsNarrowedByOnlyTesting() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        try JSONEncoder().encode(SelectiveTestingGraph(testTargetHashes: ["MyTests": "abc123"]))
            .write(to: testProductsPath.appending(component: SelectiveTestingGraph.fileName).url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))
        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())

        xcResultService.reset()
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(
                TestSummary(
                    testPlanName: nil,
                    status: .passed,
                    duration: nil,
                    testModules: [
                        TestModule(
                            name: "MyTests",
                            status: .passed,
                            duration: 0,
                            testSuites: [],
                            testCases: [
                                TestCase(
                                    name: "testExample",
                                    testSuite: "MySuite",
                                    module: "MyTests",
                                    duration: nil,
                                    status: .passed,
                                    failures: []
                                ),
                            ]
                        ),
                    ]
                )
            )
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))

        let localCacheStorage = MockCacheStoring()
        given(cacheStorageFactory)
            .cacheLocalStorage()
            .willReturn(localCacheStorage)
        given(localCacheStorage)
            .store(.any, cacheCategory: .any)
            .willReturn([])

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                noUpload: true,
                path: path,
                action: .testWithoutBuilding,
                passthroughXcodeBuildArguments: [
                    "-testProductsPath", testProductsPath.pathString,
                    "-only-testing:MyTests/MySuite/testExample",
                ]
            )
        }

        // Then
        verify(localCacheStorage)
            .store(.any, cacheCategory: .any)
            .called(0)
    }

    func test_run_testWithoutBuilding_shard_doesNotReportTheRunsSelectiveTestingHitsAsSkippedByTheShard() async throws {
        // Given
        let path = try temporaryPath()
        let extractedTestProductsPath = path.appending(component: "Extracted.xctestproducts")
        try await fileSystem.makeDirectory(at: extractedTestProductsPath)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))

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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppTests"],
                    selectiveTestingGraph: SelectiveTestingGraph(testTargetHashes: ["AppTests": "abc123"])
                )
            )

        await runMetadataStorage.update(
            selectiveTestingCacheItems: [
                path: [
                    "AppTests": .test(name: "AppTests", source: .miss, cacheCategory: .selectiveTests),
                    "CoreTests": .test(name: "CoreTests", source: .miss, cacheCategory: .selectiveTests),
                    "UITests": .test(name: "UITests", source: .miss, cacheCategory: .selectiveTests),
                    "FeatureTests": .test(name: "FeatureTests", source: .remote, cacheCategory: .selectiveTests),
                    "NetworkTests": .test(name: "NetworkTests", source: .local, cacheCategory: .selectiveTests),
                ],
            ]
        )

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())

        xcResultService.reset()
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(nil)
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(
                TestResultStatuses(testCases: [
                    .init(name: "testExample", testSuite: "AppSuite", module: "AppTests", status: .passed),
                ])
            )

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                schemeName: "App",
                path: path,
                action: .testWithoutBuilding,
                shardIndex: 0
            )
        }

        // Then
        let testRunReports = await runMetadataStorage.testRunReports
        XCTAssertEqual(
            testRunReports,
            [
                RunReportTestRun(
                    scheme: "App",
                    totalTests: 1,
                    skippedTests: 0,
                    failedTestNames: [],
                    ranTestModules: 1,
                    skippedTestModules: nil
                ),
            ]
        )
    }

    func test_run_testWithoutBuilding_shard_routesSelectiveTestHashesToLocalStorage_whenNoUpload() async throws {
        // Given
        let path = try temporaryPath()
        let extractedTestProductsPath = path.appending(component: "Extracted.xctestproducts")
        try await fileSystem.makeDirectory(at: extractedTestProductsPath)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))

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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppTests"],
                    selectiveTestingGraph: SelectiveTestingGraph(testTargetHashes: ["AppTests": "abc123"])
                )
            )

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())

        xcResultService.reset()
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(
                TestSummary(
                    testPlanName: nil,
                    status: .passed,
                    duration: nil,
                    testModules: [
                        TestModule(
                            name: "AppTests",
                            status: .passed,
                            duration: 0,
                            testSuites: [],
                            testCases: [
                                TestCase(
                                    name: "testExample",
                                    testSuite: nil,
                                    module: "AppTests",
                                    duration: nil,
                                    status: .passed,
                                    failures: []
                                ),
                            ]
                        ),
                    ]
                )
            )
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))

        let localCacheStorage = MockCacheStoring()
        given(cacheStorageFactory)
            .cacheLocalStorage()
            .willReturn(localCacheStorage)
        given(localCacheStorage)
            .store(.any, cacheCategory: .any)
            .willReturn([])

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                noUpload: true,
                path: path,
                action: .testWithoutBuilding,
                shardIndex: 0
            )
        }

        // Then — hashes stored to the local cache, never the remote cache
        verify(localCacheStorage)
            .store(
                .value([CacheStorableItem(name: "AppTests", hash: "abc123"): []]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(1)
        verify(cacheStorage)
            .store(.any, cacheCategory: .any)
            .called(0)
    }

    func test_run_testWithoutBuilding_fromBundle_uploadsSelectiveTestHashesToRemote_byDefault() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)

        let selectiveTestingGraph = SelectiveTestingGraph(
            testTargetHashes: ["MyTests": "abc123"]
        )
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        try JSONEncoder().encode(selectiveTestingGraph).write(to: graphPath.url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())

        xcResultService.reset()
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(
                TestSummary(
                    testPlanName: nil,
                    status: .passed,
                    duration: nil,
                    testModules: [
                        TestModule(
                            name: "MyTests",
                            status: .passed,
                            duration: 0,
                            testSuites: [],
                            testCases: [
                                TestCase(
                                    name: "testExample",
                                    testSuite: nil,
                                    module: "MyTests",
                                    duration: nil,
                                    status: .passed,
                                    failures: []
                                ),
                            ]
                        ),
                    ]
                )
            )
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
            )
        }

        // Then — without --no-upload, hashes are persisted to the remote cache
        verify(cacheStorage)
            .store(
                .value([CacheStorableItem(name: "MyTests", hash: "abc123"): []]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(1)
    }

    func test_run_testWithoutBuilding_shard_uploadsSelectiveTestHashesToRemote_byDefault() async throws {
        // Given
        let path = try temporaryPath()
        let extractedTestProductsPath = path.appending(component: "Extracted.xctestproducts")
        try await fileSystem.makeDirectory(at: extractedTestProductsPath)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))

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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppTests"],
                    selectiveTestingGraph: SelectiveTestingGraph(testTargetHashes: ["AppTests": "abc123"])
                )
            )

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())

        xcResultService.reset()
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(
                TestSummary(
                    testPlanName: nil,
                    status: .passed,
                    duration: nil,
                    testModules: [
                        TestModule(
                            name: "AppTests",
                            status: .passed,
                            duration: 0,
                            testSuites: [],
                            testCases: [
                                TestCase(
                                    name: "testExample",
                                    testSuite: nil,
                                    module: "AppTests",
                                    duration: nil,
                                    status: .passed,
                                    failures: []
                                ),
                            ]
                        ),
                    ]
                )
            )
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                shardIndex: 0
            )
        }

        // Then — without --no-upload, hashes are persisted to the remote cache
        verify(cacheStorage)
            .store(
                .value([CacheStorableItem(name: "AppTests", hash: "abc123"): []]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(1)
    }

    func test_run_testWithoutBuilding_shard_storesHashesOfTargetsWithoutTests_whenTheRunPasses() async throws {
        // Given
        let path = try temporaryPath()
        let extractedTestProductsPath = path.appending(component: "Extracted.xctestproducts")
        try await fileSystem.makeDirectory(at: extractedTestProductsPath)
        givenShardWithTargetWithoutTests(testProductsPath: extractedTestProductsPath)
        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                shardIndex: 0
            )
        }

        // Then — EmptyTests reports no test cases but ran in a green shard; OtherTests is another shard's
        verify(cacheStorage)
            .store(
                .value([
                    CacheStorableItem(name: "AppTests", hash: "app-hash"): [],
                    CacheStorableItem(name: "EmptyTests", hash: "empty-hash"): [],
                ]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(1)
    }

    func test_run_testWithoutBuilding_shard_doesNotStoreHashesOfTargetsWithoutTests_whenTheRunFails() async throws {
        // Given
        let path = try temporaryPath()
        let extractedTestProductsPath = path.appending(component: "Extracted.xctestproducts")
        try await fileSystem.makeDirectory(at: extractedTestProductsPath)
        givenShardWithTargetWithoutTests(testProductsPath: extractedTestProductsPath)
        given(xcodebuildController)
            .run(arguments: .any)
            .willThrow(TestError("xcodebuild failed"))

        // When
        try? await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                shardIndex: 0
            )
        }

        // Then — a failed run can't vouch for a target that reported nothing, e.g. one that crashed
        verify(cacheStorage)
            .store(
                .value([CacheStorableItem(name: "AppTests", hash: "app-hash"): []]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(1)
    }

    func test_run_testWithoutBuilding_suiteCatchAllShard_storesHashesOfTargetsWithoutTests() async throws {
        // Given — at suite granularity a target without suites lands in the catch-all, which skips
        // every suite the other shards own
        let path = try temporaryPath()
        let extractedTestProductsPath = path.appending(component: "Extracted.xctestproducts")
        try await fileSystem.makeDirectory(at: extractedTestProductsPath)
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))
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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: [],
                    skipTestIdentifiers: ["OtherTests/OtherSuite"],
                    modules: [],
                    selectiveTestingGraph: SelectiveTestingGraph(
                        testTargetHashes: ["AppTests": "app-hash", "EmptyTests": "empty-hash", "OtherTests": "other-hash"],
                        builtTestTargetNames: ["AppTests", "EmptyTests", "OtherTests"]
                    )
                )
            )
        givenTestSummaryWithOnePassingTest(module: "AppTests")
        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                shardIndex: 1
            )
        }

        // Then — OtherTests is reached into by a skip, so this shard didn't run it in full
        verify(cacheStorage)
            .store(
                .value([
                    CacheStorableItem(name: "AppTests", hash: "app-hash"): [],
                    CacheStorableItem(name: "EmptyTests", hash: "empty-hash"): [],
                ]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(1)
    }

    func test_run_testWithoutBuilding_fromBundle_storesHashesOfTargetsWithoutTests_exceptSkippedOnes() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        try JSONEncoder().encode(
            SelectiveTestingGraph(
                testTargetHashes: ["AppTests": "app-hash", "EmptyTests": "empty-hash", "SkippedTests": "skipped-hash"],
                builtTestTargetNames: ["AppTests", "EmptyTests", "SkippedTests"]
            )
        )
        .write(to: testProductsPath.appending(component: SelectiveTestingGraph.fileName).url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))
        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())
        givenTestSummaryWithOnePassingTest(module: "AppTests")

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                passthroughXcodeBuildArguments: [
                    "-testProductsPath", testProductsPath.pathString,
                    "-skip-testing:SkippedTests",
                ]
            )
        }

        // Then
        verify(cacheStorage)
            .store(
                .value([
                    CacheStorableItem(name: "AppTests", hash: "app-hash"): [],
                    CacheStorableItem(name: "EmptyTests", hash: "empty-hash"): [],
                ]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(1)
    }

    private func givenShardWithTargetWithoutTests(testProductsPath: AbsolutePath) {
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))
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
                    testIdentifiers: ["AppTests", "EmptyTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppTests", "EmptyTests"],
                    selectiveTestingGraph: SelectiveTestingGraph(
                        testTargetHashes: ["AppTests": "app-hash", "EmptyTests": "empty-hash", "OtherTests": "other-hash"],
                        builtTestTargetNames: ["AppTests", "EmptyTests", "OtherTests"]
                    )
                )
            )
        givenTestSummaryWithOnePassingTest(module: "AppTests")
    }

    private func givenTestSummaryWithOnePassingTest(module: String) {
        xcResultService.reset()
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(
                TestSummary(
                    testPlanName: nil,
                    status: .passed,
                    duration: nil,
                    testModules: [
                        TestModule(
                            name: module,
                            status: .passed,
                            duration: 0,
                            testSuites: [],
                            testCases: [
                                TestCase(
                                    name: "testExample",
                                    testSuite: nil,
                                    module: module,
                                    duration: nil,
                                    status: .passed,
                                    failures: []
                                ),
                            ]
                        ),
                    ]
                )
            )
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))
    }

    func test_run_testWithoutBuilding_skipsRunMetadataRestore_whenMissing() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)

        let selectiveTestingGraph = SelectiveTestingGraph(
            testTargetHashes: ["MyTests": "abc123"]
        )
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        try JSONEncoder().encode(selectiveTestingGraph).write(to: graphPath.url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
            )
        }

        // Then — RunMetadataStorage stays untouched (no snapshot file present)
        let buildRunId = await runMetadataStorage.buildRunId
        XCTAssertNil(buildRunId)
        let binaryCacheItems = await runMetadataStorage.binaryCacheItems
        XCTAssertTrue(binaryCacheItems.isEmpty)
        let selectiveTestingCacheItems = await runMetadataStorage.selectiveTestingCacheItems
        XCTAssertTrue(selectiveTestingCacheItems.isEmpty)
    }

    func test_run_testWithoutBuilding_fallsBackToGeneration_whenNoSelectiveTestingGraph() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, .test(workspace: .test(schemes: [.test(name: "TestScheme")])),
                    MapperEnvironment()
                )
            }
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([.test(name: "TestScheme")])

        // When
        try await testRun(
            path: path,
            action: .testWithoutBuilding,
            passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
        )

        // Then — generator SHOULD have been called since no graph file exists
        verify(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .called(1)
    }

    func test_run_testWithoutBuilding_skippedSummary_propagatesRestoredBuildRunId() async throws {
        // Given — a bundle whose selective testing graph attempts a test plan that has no
        // matching .xctestrun (i.e. selective testing pruned every target), so the test phase
        // skips xcodebuild entirely and uploads a synthesized "skipped" test summary. Before
        // this fix, uploadSkippedTestSummary hardcoded buildRunId: nil, which dropped the link
        // back to the originating build run. The restore from a real snapshot file is covered
        // by the Swift Testing restoration cases below; here we pre-populate
        // RunMetadataStorage directly to keep the test focused on the skip path's buildRunId
        // forwarding.
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        let testPlan = "IntegrationTestSuite"

        let selectiveTestingGraph = SelectiveTestingGraph(
            testTargetHashes: ["IntegrationTests": "abc123"],
            attemptedTestPlans: [testPlan]
        )
        try JSONEncoder().encode(selectiveTestingGraph)
            .write(to: testProductsPath.appending(component: SelectiveTestingGraph.fileName).url)

        await runMetadataStorage.update(buildRunId: "BUILD-RUN-ID")

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(
                .test(
                    project: .testGeneratedProject(),
                    fullHandle: "tuist/tuist",
                    url: try XCTUnwrap(URL(string: "https://tuist.dev"))
                )
            )
        given(xcodebuildController)
            .version()
            .willReturn(nil)
        given(createTestService)
            .createTest(
                fullHandle: .any,
                serverURL: .any,
                id: .any,
                testSummary: .any,
                buildRunId: .any,
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                gitRemoteURLOrigin: .any,
                isCI: .any,
                modelIdentifier: .any,
                macOSVersion: .any,
                xcodeVersion: .any,
                ciRunId: .any,
                ciProjectHandle: .any,
                ciHost: .any,
                ciProvider: .any,
                shardPlanId: .any,
                shardIndex: .any,
                onlyTestIdentifiers: .any,
                skipTestIdentifiers: .any,
                stressNewTests: .any,
                gitHistory: .any,
                coverage: .any,
                coverageEnabled: .any,
                testImpactRunId: .any
            )
            .willReturn(
                Components.Schemas.RunsTest(
                    duration: 0,
                    id: "test-id",
                    project_id: 1,
                    test_case_runs: [],
                    _type: .test,
                    url: "https://tuist.dev/tuist/tuist/tests/test-runs/test-id"
                )
            )

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                testPlanConfiguration: TestPlanConfiguration(testPlan: testPlan),
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
            )
        }

        // Then — the buildRunId from RunMetadataStorage is forwarded to createTest so the
        // test run record links back to the build run.
        verify(createTestService)
            .createTest(
                fullHandle: .value("tuist/tuist"),
                serverURL: .any,
                id: .any,
                testSummary: .any,
                buildRunId: .value("BUILD-RUN-ID"),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                gitRemoteURLOrigin: .any,
                isCI: .any,
                modelIdentifier: .any,
                macOSVersion: .any,
                xcodeVersion: .any,
                ciRunId: .any,
                ciProjectHandle: .any,
                ciHost: .any,
                ciProvider: .any,
                shardPlanId: .any,
                shardIndex: .any,
                onlyTestIdentifiers: .any,
                skipTestIdentifiers: .any,
                stressNewTests: .any,
                gitHistory: .any,
                coverage: .any,
                coverageEnabled: .any,
                testImpactRunId: .any
            )
            .called(1)
    }

    func test_run_testWithoutBuilding_skippedSummary_capturesTestModulesSkippedBySelectiveTesting() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        let testPlan = "IntegrationTestSuite"

        let selectiveTestingGraph = SelectiveTestingGraph(
            testTargetHashes: ["IntegrationTests": "abc123", "UnitTests": "def456"],
            attemptedTestPlans: [testPlan]
        )
        try JSONEncoder().encode(selectiveTestingGraph)
            .write(to: testProductsPath.appending(component: SelectiveTestingGraph.fileName).url)

        await runMetadataStorage.update(
            selectiveTestingCacheItems: [
                path: [
                    "IntegrationTests": .test(name: "IntegrationTests", source: .remote, cacheCategory: .selectiveTests),
                    "UnitTests": .test(name: "UnitTests", source: .local, cacheCategory: .selectiveTests),
                ],
            ]
        )

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))
        given(xcodebuildController)
            .version()
            .willReturn(nil)
        given(createTestService)
            .createTest(
                fullHandle: .any, serverURL: .any, id: .any, testSummary: .any,
                buildRunId: .any, gitBranch: .any, gitCommitSHA: .any, gitRef: .any,
                gitRemoteURLOrigin: .any, isCI: .any, modelIdentifier: .any,
                macOSVersion: .any, xcodeVersion: .any, ciRunId: .any,
                ciProjectHandle: .any, ciHost: .any, ciProvider: .any,
                shardPlanId: .any, shardIndex: .any, onlyTestIdentifiers: .any, skipTestIdentifiers: .any,
                stressNewTests: .any,
                gitHistory: .any,
                coverage: .any,
                coverageEnabled: .any,
                testImpactRunId: .any
            )
            .willReturn(
                Components.Schemas.RunsTest(
                    duration: 0,
                    id: "test-id",
                    project_id: 1,
                    test_case_runs: [],
                    _type: .test,
                    url: "https://tuist.dev/tuist/tuist/tests/test-runs/test-id"
                )
            )

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                testPlanConfiguration: TestPlanConfiguration(testPlan: testPlan),
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
            )
        }

        // Then
        let testRunReports = await runMetadataStorage.testRunReports
        XCTAssertEqual(
            testRunReports,
            [
                RunReportTestRun(
                    scheme: testPlan,
                    totalTests: 0,
                    skippedTests: 0,
                    failedTestNames: [],
                    ranTestModules: 0,
                    skippedTestModules: 2
                ),
            ]
        )
    }

    func test_run_testWithoutBuilding_skipsWhenRequestedTestPlanXCTestRunIsMissing() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        let testPlan = "IntegrationTestSuite"

        let selectiveTestingGraph = SelectiveTestingGraph(
            testTargetHashes: ["IntegrationTests": "abc123"],
            attemptedTestPlans: [testPlan]
        )
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        let data = try JSONEncoder().encode(selectiveTestingGraph)
        try data.write(to: graphPath.url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                testPlanConfiguration: TestPlanConfiguration(testPlan: testPlan),
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
            )
        }

        // Then
        verify(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .called(0)

        verify(xcodebuildController)
            .run(arguments: .any)
            .called(0)
    }

    func test_run_testWithoutBuilding_skipsWhenRequestedSchemeXCTestRunIsMissing() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        let schemeName = "App"

        let selectiveTestingGraph = SelectiveTestingGraph(
            testTargetHashes: ["UnitTests": "abc123"],
            attemptedTestPlans: [schemeName]
        )
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        let data = try JSONEncoder().encode(selectiveTestingGraph)
        try data.write(to: graphPath.url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                schemeName: schemeName,
                path: path,
                action: .testWithoutBuilding,
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
            )
        }

        // Then
        verify(xcodebuildController)
            .run(arguments: .any)
            .called(0)
    }

    func test_run_testWithoutBuilding_doesNotSkipWhenRequestedTestPlanXCTestRunIsPresent() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        let requestedTestPlan = "IntegrationTestSuite"

        let selectiveTestingGraph = SelectiveTestingGraph(
            testTargetHashes: ["UnitTests": "abc123"],
            attemptedTestPlans: [requestedTestPlan]
        )
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        let data = try JSONEncoder().encode(selectiveTestingGraph)
        try data.write(to: graphPath.url)
        // Simulate xcodebuild having emitted the .xctestrun for the requested plan.
        let xctestrunPath = testProductsPath.appending(component: "\(requestedTestPlan).xctestrun")
        try Data().write(to: xctestrunPath.url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn()

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                testPlanConfiguration: TestPlanConfiguration(testPlan: requestedTestPlan),
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
            )
        }

        // Then
        verify(xcodebuildController)
            .run(arguments: .any)
            .called(1)
    }

    func test_run_testWithoutBuilding_doesNotSkipUnknownTestPlan() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        let typoTestPlan = "TpyoTestPlan"

        let selectiveTestingGraph = SelectiveTestingGraph(
            testTargetHashes: ["UnitTests": "abc123"],
            attemptedTestPlans: ["IntegrationTestSuite"]
        )
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        let data = try JSONEncoder().encode(selectiveTestingGraph)
        try data.write(to: graphPath.url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        let error = CommandError.terminated(
            66,
            stderr: "xcodebuild: error: xctestproducts does not contain test plan: \(typoTestPlan)",
            command: ["xcodebuild", "test-without-building"]
        )
        given(xcodebuildController)
            .run(arguments: .any)
            .willThrow(error)

        // When / Then
        do {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                testPlanConfiguration: TestPlanConfiguration(testPlan: typoTestPlan),
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
            )
            XCTFail("Expected xcodebuild to throw")
        } catch let CommandError.terminated(exitCode, stderr, command) {
            XCTAssertEqual(exitCode, 66)
            XCTAssertEqual(
                stderr,
                "xcodebuild: error: xctestproducts does not contain test plan: \(typoTestPlan)"
            )
            XCTAssertEqual(command, ["xcodebuild", "test-without-building"])
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func test_run_testWithoutBuilding_doesNotSkipWhenLegacyGraphHasNoAttemptedTestPlans() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        let testPlan = "IntegrationTestSuite"

        // Simulate a bundle written by an older CLI: only `testTargetHashes`,
        // no `attemptedTestPlans` field.
        let legacyJSON = #"{"testTargetHashes":{"IntegrationTests":"abc123"}}"#
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        try Data(legacyJSON.utf8).write(to: graphPath.url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn()

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                testPlanConfiguration: TestPlanConfiguration(testPlan: testPlan),
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
            )
        }

        // Then
        verify(xcodebuildController)
            .run(arguments: .any)
            .called(1)
    }

    func test_run_build_passesShardArchivePathToShardPlanService() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "TestProducts.xctestproducts")
        let shardArchivePath = path.appending(components: "artifacts", "bundle.aar")
        let projectPath = AbsolutePath.root.appending(component: "Project")
        let scheme = Scheme.test(name: "ProjectScheme")
        let graph: Graph = .test(
            workspace: .test(schemes: [scheme]),
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [
                        .test(name: "AppTests", product: .unitTests),
                    ]
                ),
            ]
        )
        try await fileSystem.makeDirectory(at: testProductsPath)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, graph,
                    MapperEnvironment()
                )
            }

        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([scheme])

        given(shardPlanService)
            .plan(
                xctestproductsPath: .any,
                projectPath: .any,
                reference: .any,
                shardGranularity: .any,
                shardMin: .any,
                shardMax: .any,
                shardTotal: .any,
                shardMaxDuration: .any,
                fullHandle: .any,
                serverURL: .any,
                buildRunId: .any,
                requestedTestIdentifiers: .any,
                skipUpload: .any,
                archivePath: .any,
                testImpactRunId: .any
            )
            .willReturn(
                Components.Schemas.ShardPlan(
                    id: "plan-id",
                    reference: "ref",
                    shard_count: 2,
                    shards: [],
                    upload_url: "https://tuist.dev/api/projects/tuist/tuist/tests/shards/upload/start"
                )
            )

        // When
        try await testRun(
            path: path,
            platform: "iOS",
            action: .build,
            passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString],
            shardTotal: 2,
            shardArchivePath: shardArchivePath
        )

        // Then
        verify(shardPlanService)
            .plan(
                xctestproductsPath: .value(testProductsPath),
                projectPath: .any,
                reference: .any,
                shardGranularity: .any,
                shardMin: .any,
                shardMax: .any,
                shardTotal: .value(2),
                shardMaxDuration: .any,
                fullHandle: .value("tuist/tuist"),
                serverURL: .any,
                buildRunId: .any,
                requestedTestIdentifiers: .any,
                skipUpload: .value(false),
                archivePath: .value(shardArchivePath),
                testImpactRunId: .any
            )
            .called(1)
    }

    func test_run_testWithoutBuilding_appliesQuarantinedSkipTestTargets_whenRunningFromBundle() async throws {
        // Given — a CI runner picks up an already-built .xctestproducts bundle and runs
        // `tuist test --without-building -testProductsPath ...`. The bundle bypass path used to
        // skip the quarantine fetch entirely, so tests marked as skipped in the dashboard kept
        // executing on the test VM. This test pins the fix: skipped quarantined tests must reach
        // xcodebuild as `-skip-testing` entries.
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)

        let selectiveTestingGraph = SelectiveTestingGraph(testTargetHashes: ["MyTests": "abc123"])
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        try JSONEncoder().encode(selectiveTestingGraph).write(to: graphPath.url)

        configLoader.reset()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))

        let skippedIdentifier = try TestIdentifier(
            target: "AppTests", class: "BrokenSuite", method: "testBroken()"
        )
        testCaseListService.reset()
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.muted))
            .willReturn([])
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.skipped))
            .willReturn([skippedIdentifier])

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn()

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
            )
        }

        // Then — quarantine list was fetched and the skipped test landed in xcodebuild's
        // -skip-testing flags.
        verify(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.skipped))
            .called(1)
        verify(xcodebuildController)
            .run(arguments: .matching { args in
                args.containsConsecutive("-skip-testing", skippedIdentifier.description)
            })
            .called(1)
    }

    func test_run_testWithoutBuilding_skipsQuarantineFetch_whenSkipQuarantineIsTrue_fromBundle() async throws {
        // Given — same bundle bypass setup, but the caller opted out of quarantine via
        // --skip-quarantine. The fetch must not happen and no -skip-testing entries should be
        // synthesized.
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)

        let selectiveTestingGraph = SelectiveTestingGraph(testTargetHashes: ["MyTests": "abc123"])
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        try JSONEncoder().encode(selectiveTestingGraph).write(to: graphPath.url)

        configLoader.reset()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn()

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString],
                skipQuarantine: true
            )
        }

        // Then
        verify(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .any)
            .called(0)
    }

    func test_run_shard_appliesQuarantinedSkipTestTargets() async throws {
        // Given — sharded test-without-building runs went through `runShard`, which bypassed the
        // quarantine fetch the same way the bundle path did. This test pins that quarantined
        // skipped tests now reach xcodebuild on shard runs too.
        let path = try temporaryPath()
        let extractedTestProductsPath = path.appending(component: "Extracted.xctestproducts")
        try await fileSystem.makeDirectory(at: extractedTestProductsPath)

        configLoader.reset()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))

        let skippedIdentifier = try TestIdentifier(
            target: "AppTests", class: "BrokenSuite", method: "testBroken()"
        )
        testCaseListService.reset()
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.muted))
            .willReturn([])
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.skipped))
            .willReturn([skippedIdentifier])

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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppTests"],
                    selectiveTestingGraph: nil
                )
            )

        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn()

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                shardIndex: 0
            )
        }

        // Then
        verify(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.skipped))
            .called(1)
        verify(xcodebuildController)
            .run(arguments: .matching { args in
                args.containsConsecutive("-skip-testing", skippedIdentifier.description)
            })
            .called(1)
        // The shard's selection is forwarded as `-only-testing` (xctestrun OnlyTestIdentifiers
        // does not filter Swift Testing tests).
        verify(xcodebuildController)
            .run(arguments: .matching { args in
                args.containsConsecutive("-only-testing", "AppTests")
            })
            .called(1)
    }

    func test_run_shard_passes_when_only_muted_tests_fail() async throws {
        // Given
        let path = try temporaryPath()
        let mutedTest = try givenShardWithFailingMutedTest(path: path, onlyMutedTestsFailed: true)

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                resultBundlePath: path.appending(component: "Shard.xcresult"),
                shardIndex: 0,
                mode: .remote
            )
        }

        // Then
        verify(uploadResultBundleService)
            .uploadResultBundle(
                resultBundlePath: .any,
                config: .any,
                quarantinedTests: .value([mutedTest]),
                buildRunId: .any,
                shardPlanId: .value("plan-123"),
                shardIndex: .value(0),
                onlyTestIdentifiers: .any,
                skipTestIdentifiers: .any,
                stressNewTests: .any,
                stressResultBundlePaths: .any,
                scheme: .any
            )
            .called(1)
    }

    func test_run_shard_rethrows_when_a_test_that_is_not_muted_fails() async throws {
        // Given
        let path = try temporaryPath()
        try givenShardWithFailingMutedTest(path: path, onlyMutedTestsFailed: false)

        // When / Then
        await XCTAssertThrowsSpecific(
            try await AlertController.$current.withValue(AlertController()) {
                try await testRun(
                    path: path,
                    action: .testWithoutBuilding,
                    resultBundlePath: path.appending(component: "Shard.xcresult"),
                    shardIndex: 0,
                    mode: .remote
                )
            },
            ShardTestError.failed
        )
    }

    func test_run_testWithoutBuilding_fromBundle_passes_when_only_muted_tests_fail() async throws {
        // Given
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        let selectiveTestingGraph = SelectiveTestingGraph(testTargetHashes: ["AppTests": "abc123"])
        try JSONEncoder().encode(selectiveTestingGraph)
            .write(to: testProductsPath.appending(component: SelectiveTestingGraph.fileName).url)
        let mutedTest = try givenFailingMutedTest(path: path, onlyMutedTestsFailed: true)

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                resultBundlePath: path.appending(component: "Shard.xcresult"),
                passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString],
                mode: .remote
            )
        }

        // Then
        verify(uploadResultBundleService)
            .uploadResultBundle(
                resultBundlePath: .any,
                config: .any,
                quarantinedTests: .value([mutedTest]),
                buildRunId: .any,
                shardPlanId: .any,
                shardIndex: .any,
                onlyTestIdentifiers: .any,
                skipTestIdentifiers: .any,
                stressNewTests: .any,
                stressResultBundlePaths: .any,
                scheme: .any
            )
            .called(1)
    }

    func test_run_shard_records_coverage_evidence_and_exports_coverage_right_after_the_run() async throws {
        for runFails in [false, true] {
            // Given
            let path = try temporaryPath()
            try givenShardWithFailingMutedTest(path: path, onlyMutedTestsFailed: runFails)
            let derivedDataPath = path.appending(component: "ShardDerivedData")
            let resultBundlePath = path.appending(component: "Shard.xcresult")
            let session = TestCoverageEvidenceSession(
                directory: path.appending(component: "evidence"),
                environment: ["TEST_RUNNER_TEST_COVERAGE_ATTRIBUTION_DIR": "/evidence"]
            )
            let testCoverageEvidenceService = MockTestCoverageEvidenceServicing()
            let coverageExportService = MockCoverageExportServicing()
            given(testCoverageEvidenceService)
                .prepare(platform: .any, config: .any)
                .willReturn(session)
            given(testCoverageEvidenceService)
                .record(session: .any, resultBundlePath: .any, derivedDataDirectory: .any)
                .willReturn(nil)
            given(coverageExportService)
                .export(resultBundlePath: .any, derivedDataDirectory: .any, config: .any, runStartedAt: .any)
                .willReturn(nil)
            subject = subjectCollectingCoverage(
                testCoverageEvidenceService: testCoverageEvidenceService,
                coverageExportService: coverageExportService
            )
            xcodebuildController.reset()
            let environmentDuringRun = LockedValue<[String: String]>([:])
            given(xcodebuildController)
                .run(arguments: .any)
                .willProduce { _ in
                    environmentDuringRun.mutate { $0 = XcodeBuildEnvironment.additionalVariables }
                    if runFails { throw ShardTestError.failed }
                }

            // When
            try await AlertController.$current.withValue(AlertController()) {
                try await testRun(
                    runId: "run-\(runFails)",
                    path: path,
                    platform: "macos",
                    action: .testWithoutBuilding,
                    resultBundlePath: resultBundlePath,
                    derivedDataPath: derivedDataPath.pathString,
                    shardIndex: 0,
                    mode: .remote
                )
            }

            // Then
            XCTAssertEqual(environmentDuringRun.value, session.environment)
            verify(testCoverageEvidenceService)
                .prepare(platform: .value(.macOS), config: .any)
                .called(1)
            verify(testCoverageEvidenceService)
                .record(
                    session: .value(session),
                    resultBundlePath: .value(resultBundlePath),
                    derivedDataDirectory: .value(derivedDataPath)
                )
                .called(1)
            verify(coverageExportService)
                .export(
                    resultBundlePath: .value(resultBundlePath),
                    derivedDataDirectory: .value(derivedDataPath),
                    config: .any,
                    runStartedAt: .any
                )
                .called(1)
        }
    }

    func test_run_testWithoutBuilding_fromBundle_collects_coverage_under_the_passthrough_derived_data() async throws {
        try await withMockedEnvironment {
            Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = "1"
            // Given
            let path = try temporaryPath()
            let testProductsPath = path.appending(component: "MyApp.xctestproducts")
            try await fileSystem.makeDirectory(at: testProductsPath)
            try JSONEncoder().encode(SelectiveTestingGraph(testTargetHashes: ["AppTests": "abc123"]))
                .write(to: testProductsPath.appending(component: SelectiveTestingGraph.fileName).url)
            try givenFailingMutedTest(path: path, onlyMutedTestsFailed: false)
            let resultBundlePath = path.appending(component: "Shard.xcresult")
            let derivedDataPath = path.appending(component: "DerivedData")
            let session = TestCoverageEvidenceSession(directory: path.appending(component: "evidence"), environment: [:])
            let (testCoverageEvidenceService, coverageExportService) = givenCoverageCollection(path: path)
            let arguments = givenXcodebuildWritingDerivedData()

            // When
            try await AlertController.$current.withValue(AlertController()) {
                try await testRun(
                    path: path,
                    action: .testWithoutBuilding,
                    resultBundlePath: resultBundlePath,
                    passthroughXcodeBuildArguments: [
                        "-testProductsPath", testProductsPath.pathString,
                        "-destination", "platform=iOS Simulator,id=device-id",
                        "-derivedDataPath", derivedDataPath.pathString,
                    ],
                    mode: .remote
                )
            }

            // Then
            verify(testCoverageEvidenceService)
                .prepare(platform: .value(.iOSSimulator), config: .any)
                .called(1)
            verify(testCoverageEvidenceService)
                .record(
                    session: .value(session),
                    resultBundlePath: .value(resultBundlePath),
                    derivedDataDirectory: .value(derivedDataPath)
                )
                .called(1)
            verify(coverageExportService)
                .export(
                    resultBundlePath: .value(resultBundlePath),
                    derivedDataDirectory: .value(derivedDataPath),
                    config: .any,
                    runStartedAt: .any
                )
                .called(1)
            XCTAssertEqual(arguments.value.filter { $0 == "-derivedDataPath" }.count, 1)
            let derivedDataPathExists = try await fileSystem.exists(derivedDataPath)
            XCTAssertTrue(derivedDataPathExists)
        }
    }

    func test_run_testWithoutBuilding_fromBundle_resolves_the_platform_of_a_simulator_destination_by_id() async throws {
        for (runtimeName, evidencePlatform, testPlatform) in [
            ("iOS 26.0", .iOSSimulator, .iOS),
            ("tvOS 26.0", .tvOSSimulator, .tvOS),
            ("watchOS 26.0", .watchOSSimulator, .watchOS),
            ("visionOS 26.0", .visionOSSimulator, .visionOS),
            (nil, nil, nil),
        ] as [(String?, TestCoverageEvidencePlatform?, XcodeGraph.Platform?)] {
            try await withMockedEnvironment {
                Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = "1"
                // Given
                runMetadataStorage = RunMetadataStorage()
                let path = try temporaryPath()
                let testProductsPath = path.appending(component: "MyApp.xctestproducts")
                try await fileSystem.makeDirectory(at: testProductsPath)
                try JSONEncoder().encode(SelectiveTestingGraph(testTargetHashes: ["AppTests": "abc123"]))
                    .write(to: testProductsPath.appending(component: SelectiveTestingGraph.fileName).url)
                try givenFailingMutedTest(path: path, onlyMutedTestsFailed: false)
                let (testCoverageEvidenceService, _) = givenCoverageCollection(path: path)
                _ = givenXcodebuildWritingDerivedData()
                simulatorController.reset()
                if let runtimeName {
                    given(simulatorController)
                        .findAvailableDevice(udid: .value("simulator-id"))
                        .willReturn(.test(device: .test(udid: "simulator-id"), runtime: .test(name: runtimeName)))
                } else {
                    given(simulatorController)
                        .findAvailableDevice(udid: .value("simulator-id"))
                        .willThrow(SimulatorControllerError.simulatorNotFound(udid: "simulator-id"))
                }

                // When
                try await AlertController.$current.withValue(AlertController()) {
                    try await testRun(
                        runId: "run-\(runtimeName ?? "missing")",
                        path: path,
                        action: .testWithoutBuilding,
                        resultBundlePath: path.appending(component: "Shard.xcresult"),
                        passthroughXcodeBuildArguments: [
                            "-testProductsPath", testProductsPath.pathString,
                            "-destination", "id=simulator-id",
                        ],
                        mode: .remote
                    )
                }

                // Then
                verify(testCoverageEvidenceService)
                    .prepare(platform: .value(evidencePlatform), config: .any)
                    .called(1)
                let recordedTestPlatform = await runMetadataStorage.testPlatform
                XCTAssertEqual(recordedTestPlatform, testPlatform)
            }
        }
    }

    func test_run_shard_targets_the_platform_of_the_resolved_simulator() async throws {
        for (platform, runtimeName, expectedDestination) in [
            ("tvos", "tvOS 18.5", "platform=tvOS Simulator,id=simulator-id"),
            ("watchos", "watchOS 11.5", "platform=watchOS Simulator,id=simulator-id"),
        ] {
            try await withMockedEnvironment {
                Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = "0"
                // Given
                let path = try temporaryPath()
                try givenShardWithFailingMutedTest(path: path, onlyMutedTestsFailed: false)
                let arguments = givenXcodebuildWritingDerivedData()
                simulatorController.reset()
                given(simulatorController)
                    .findAvailableDevice(deviceName: .value("Simulator"), version: .any)
                    .willReturn(.test(device: .test(udid: "simulator-id"), runtime: .test(name: runtimeName)))

                // When
                try await AlertController.$current.withValue(AlertController()) {
                    try await testRun(
                        runId: "run-\(platform)",
                        path: path,
                        deviceName: "Simulator",
                        platform: platform,
                        action: .testWithoutBuilding,
                        resultBundlePath: path.appending(component: "Shard.xcresult"),
                        shardIndex: 0,
                        mode: .remote
                    )
                }

                // Then
                let destination = arguments.value.firstIndex(of: "-destination").map { arguments.value[$0 + 1] }
                XCTAssertEqual(destination, expectedDestination)
            }
        }
    }

    func test_run_shard_collects_coverage_under_a_run_scoped_derived_data_when_none_is_passed() async throws {
        for uploadsCoverage in [true, false] {
            try await withMockedEnvironment {
                Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = uploadsCoverage ? "1" : "0"
                // Given
                let path = try temporaryPath()
                try givenShardWithFailingMutedTest(path: path, onlyMutedTestsFailed: false)
                let runDerivedDataPath = try cacheDirectoriesProvider.cacheDirectory(for: .runs)
                    .appending(components: "run-\(uploadsCoverage)", "DerivedData")
                let (testCoverageEvidenceService, coverageExportService) = givenCoverageCollection(path: path)
                let arguments = givenXcodebuildWritingDerivedData()

                // When
                try await AlertController.$current.withValue(AlertController()) {
                    try await testRun(
                        runId: "run-\(uploadsCoverage)",
                        path: path,
                        platform: "macos",
                        action: .testWithoutBuilding,
                        resultBundlePath: path.appending(component: "Shard.xcresult"),
                        shardIndex: 0,
                        mode: .remote
                    )
                }

                // Then
                try await assertCollectedCoverage(
                    under: uploadsCoverage ? runDerivedDataPath : nil,
                    arguments: arguments.value,
                    testCoverageEvidenceService: testCoverageEvidenceService,
                    coverageExportService: coverageExportService
                )
            }
        }
    }

    func test_run_testWithoutBuilding_fromBundle_collects_coverage_under_a_run_scoped_derived_data_when_none_is_passed(
    ) async throws {
        try await withMockedEnvironment {
            Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = "1"
            // Given
            let path = try temporaryPath()
            let testProductsPath = path.appending(component: "MyApp.xctestproducts")
            try await fileSystem.makeDirectory(at: testProductsPath)
            try JSONEncoder().encode(SelectiveTestingGraph(testTargetHashes: ["AppTests": "abc123"]))
                .write(to: testProductsPath.appending(component: SelectiveTestingGraph.fileName).url)
            try givenFailingMutedTest(path: path, onlyMutedTestsFailed: false)
            let runDerivedDataPath = try cacheDirectoriesProvider.cacheDirectory(for: .runs)
                .appending(components: "bundle-run", "DerivedData")
            let (testCoverageEvidenceService, coverageExportService) = givenCoverageCollection(path: path)
            let arguments = givenXcodebuildWritingDerivedData()

            // When
            try await AlertController.$current.withValue(AlertController()) {
                try await testRun(
                    runId: "bundle-run",
                    path: path,
                    action: .testWithoutBuilding,
                    resultBundlePath: path.appending(component: "Shard.xcresult"),
                    passthroughXcodeBuildArguments: [
                        "-testProductsPath", testProductsPath.pathString,
                        "-destination", "platform=iOS Simulator,id=device-id",
                    ],
                    mode: .remote
                )
            }

            // Then
            try await assertCollectedCoverage(
                under: runDerivedDataPath,
                arguments: arguments.value,
                testCoverageEvidenceService: testCoverageEvidenceService,
                coverageExportService: coverageExportService
            )
        }
    }

    private func givenCoverageCollection(
        path: AbsolutePath
    ) -> (MockTestCoverageEvidenceServicing, MockCoverageExportServicing) {
        let testCoverageEvidenceService = MockTestCoverageEvidenceServicing()
        let coverageExportService = MockCoverageExportServicing()
        given(testCoverageEvidenceService)
            .prepare(platform: .any, config: .any)
            .willReturn(TestCoverageEvidenceSession(directory: path.appending(component: "evidence"), environment: [:]))
        given(testCoverageEvidenceService)
            .record(session: .any, resultBundlePath: .any, derivedDataDirectory: .any)
            .willReturn(nil)
        given(coverageExportService)
            .export(resultBundlePath: .any, derivedDataDirectory: .any, config: .any, runStartedAt: .any)
            .willReturn(nil)
        subject = subjectCollectingCoverage(
            testCoverageEvidenceService: testCoverageEvidenceService,
            coverageExportService: coverageExportService
        )
        return (testCoverageEvidenceService, coverageExportService)
    }

    /// Stubs xcodebuild to write the profile where it would, so the test sees what is left behind.
    private func givenXcodebuildWritingDerivedData() -> LockedValue<[String]> {
        let arguments = LockedValue<[String]>([])
        xcodebuildController.reset()
        given(xcodebuildController)
            .run(arguments: .any)
            .willProduce { runArguments in
                arguments.mutate { $0 = runArguments }
                if let index = runArguments.firstIndex(of: "-derivedDataPath") {
                    try FileManager.default.createDirectory(
                        atPath: "\(runArguments[index + 1])/Build/ProfileData",
                        withIntermediateDirectories: true
                    )
                }
            }
        return arguments
    }

    private func assertCollectedCoverage(
        under derivedDataPath: AbsolutePath?,
        arguments: [String],
        testCoverageEvidenceService: MockTestCoverageEvidenceServicing,
        coverageExportService: MockCoverageExportServicing,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let passedDerivedDataPath = arguments.firstIndex(of: "-derivedDataPath").map { arguments[$0 + 1] }
        XCTAssertEqual(passedDerivedDataPath, derivedDataPath?.pathString, file: file, line: line)
        verify(testCoverageEvidenceService)
            .record(session: .any, resultBundlePath: .any, derivedDataDirectory: .value(derivedDataPath))
            .called(1)
        verify(coverageExportService)
            .export(
                resultBundlePath: .any,
                derivedDataDirectory: .value(derivedDataPath),
                config: .any,
                runStartedAt: .any
            )
            .called(1)
        if let derivedDataPath {
            let exists = try await fileSystem.exists(derivedDataPath)
            XCTAssertFalse(exists, "The run-scoped derived data is left behind", file: file, line: line)
        }
    }

    private func subjectCollectingCoverage(
        testCoverageEvidenceService: TestCoverageEvidenceServicing,
        coverageExportService: CoverageExportServicing
    ) -> TestService {
        TestService(
            cacheStorageFactory: cacheStorageFactory,
            xcodebuildController: xcodebuildController,
            simulatorController: simulatorController,
            cacheDirectoriesProvider: cacheDirectoriesProvider,
            configLoader: configLoader,
            xcResultService: xcResultService,
            uploadResultBundleService: uploadResultBundleService,
            testCoverageEvidenceService: testCoverageEvidenceService,
            coverageExportService: coverageExportService,
            serverEnvironmentService: serverEnvironmentService,
            testQuarantineService: testQuarantineService,
            testCaseListService: testCaseListService,
            shardService: shardService,
            uploadBuildRunService: uploadBuildRunService
        )
    }

    private enum ShardTestError: Error, Equatable {
        case failed
    }

    @discardableResult
    private func givenShardWithFailingMutedTest(
        path: AbsolutePath,
        onlyMutedTestsFailed: Bool
    ) throws -> TestIdentifier {
        let extractedTestProductsPath = path.appending(component: "Extracted.xctestproducts")
        try FileManager.default.createDirectory(at: extractedTestProductsPath.url, withIntermediateDirectories: true)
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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppTests"],
                    selectiveTestingGraph: nil
                )
            )
        return try givenFailingMutedTest(path: path, onlyMutedTestsFailed: onlyMutedTestsFailed)
    }

    private func givenFailingMutedTest(path: AbsolutePath, onlyMutedTestsFailed: Bool) throws -> TestIdentifier {
        try FileManager.default.createDirectory(
            at: path.appending(component: "Shard.xcresult").url,
            withIntermediateDirectories: true
        )

        configLoader.reset()
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))

        let mutedTest = try TestIdentifier(target: "AppTests", class: "FlakySuite", method: "testFlaky()")
        testCaseListService.reset()
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.muted))
            .willReturn([mutedTest])
        given(testCaseListService)
            .listAllTestCases(fullHandle: .any, serverURL: .any, state: .value(.skipped))
            .willReturn([])

        given(xcodebuildController)
            .run(arguments: .any)
            .willThrow(ShardTestError.failed)

        let testStatuses = TestResultStatuses(testCases: [
            .init(name: "testFlaky()", testSuite: "FlakySuite", module: "AppTests", status: .failed),
        ])
        xcResultService.reset()
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(nil)
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(testStatuses)
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)

        testQuarantineService.reset()
        given(testQuarantineService)
            .onlyQuarantinedTestsFailed(testStatuses: .any, quarantinedTests: .value([mutedTest]))
            .willReturn(onlyMutedTestsFailed)

        given(uploadResultBundleService)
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
            .willReturn(
                Components.Schemas.RunsTest(
                    duration: 0,
                    id: "stub",
                    project_id: 0,
                    test_case_runs: [],
                    _type: .test,
                    url: ""
                )
            )
        return mutedTest
    }

    func test_run_build_writesSelectiveTestingGraph_whenTestProductsPathIsRelative() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        let bundleName = "MyApp.xctestproducts"
        let testProductsPath = path.appending(component: bundleName)
        try await fileSystem.makeDirectory(at: testProductsPath)

        let projectPath = path.appending(component: "Project")
        let scheme = Scheme.test(name: "TestScheme")
        let graph: Graph = .test(
            workspace: .test(schemes: [.test(name: "App-Workspace")]),
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [.test(name: "TargetA")],
                    schemes: [scheme]
                ),
            ]
        )
        var environment = MapperEnvironment()
        environment.initialGraph = graph
        environment.targetTestHashes = [projectPath: ["TargetA": "hash-a"]]

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, graph, environment)
            }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([scheme])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willProduce { scheme, _, _, _, _, _ in
                GraphTarget.test(target: Target.test(name: scheme.name))
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            schemeName: "TestScheme",
            path: path,
            action: .build,
            passthroughXcodeBuildArguments: ["-testProductsPath", bundleName]
        )

        // Then — the selective testing graph should have been written into the bundle
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        let exists = try await fileSystem.exists(graphPath)
        XCTAssertTrue(exists, "Expected selective testing graph at \(graphPath.pathString)")
        let writtenGraph: SelectiveTestingGraph = try await fileSystem.readJSONFile(at: graphPath)
        XCTAssertEqual(writtenGraph.attemptedTestPlans, ["TestScheme"])
    }

    /// Regression: without a `-testProductsPath` the build side used to only persist the selective
    /// testing graph if xcodebuild happened to emit an `.xctestproducts` bundle. CI pipelines that
    /// cache raw `.xctestrun` files (built with `xcodebuild build-for-testing`) had no way to reuse
    /// the graph later. Persisting the graph next to any xctestrun file in derived data lets a
    /// subsequent `tuist test --without-building -- -xctestrun <path>` skip project generation.
    func test_run_build_writesSelectiveTestingGraphNextToXctestrunInDerivedData() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        let derivedDataPath = path.appending(component: "DerivedData")
        let buildProductsPath = derivedDataPath.appending(components: "Build", "Products")
        try await fileSystem.makeDirectory(at: buildProductsPath)
        let xctestrunPath = buildProductsPath.appending(component: "MyApp_iphonesimulator.xctestrun")
        try Data().write(to: xctestrunPath.url)

        let projectPath = path.appending(component: "Project")
        let scheme = Scheme.test(name: "TestScheme")
        let graph: Graph = .test(
            workspace: .test(schemes: [.test(name: "App-Workspace")]),
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [.test(name: "TargetA")],
                    schemes: [scheme]
                ),
            ]
        )
        var environment = MapperEnvironment()
        environment.initialGraph = graph
        environment.targetTestHashes = [projectPath: ["TargetA": "hash-a"]]

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, graph, environment)
            }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([scheme])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willProduce { scheme, _, _, _, _, _ in
                GraphTarget.test(target: Target.test(name: scheme.name))
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            schemeName: "TestScheme",
            path: path,
            action: .build,
            derivedDataPath: derivedDataPath.pathString
        )

        // Then — the graph sits next to the xctestrun so a later --without-building run finds it.
        let graphPath = buildProductsPath.appending(component: SelectiveTestingGraph.fileName)
        let exists = try await fileSystem.exists(graphPath)
        XCTAssertTrue(exists, "Expected selective testing graph next to xctestrun at \(graphPath.pathString)")
        let writtenGraph: SelectiveTestingGraph = try await fileSystem.readJSONFile(at: graphPath)
        XCTAssertEqual(writtenGraph.attemptedTestPlans, ["TestScheme"])
    }

    /// Guards the write helper from dropping a stray `selective-testing-graph.json` in a
    /// derived-data tree that never went through `build-for-testing` (nothing to pair it with).
    func test_run_build_doesNotWriteSelectiveTestingGraph_whenDerivedDataHasNoXctestrun() async throws {
        // Given — derived data exists but contains no xctestrun files (e.g., the user only
        // built libraries, not test bundles).
        givenGenerator()
        let path = try temporaryPath()
        let derivedDataPath = path.appending(component: "DerivedData")
        let buildProductsPath = derivedDataPath.appending(components: "Build", "Products")
        try await fileSystem.makeDirectory(at: buildProductsPath)

        let projectPath = path.appending(component: "Project")
        let scheme = Scheme.test(name: "TestScheme")
        let graph: Graph = .test(
            workspace: .test(schemes: [.test(name: "App-Workspace")]),
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [.test(name: "TargetA")],
                    schemes: [scheme]
                ),
            ]
        )
        var environment = MapperEnvironment()
        environment.initialGraph = graph
        environment.targetTestHashes = [projectPath: ["TargetA": "hash-a"]]

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in (path, graph, environment) }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([scheme])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willProduce { scheme, _, _, _, _, _ in
                GraphTarget.test(target: Target.test(name: scheme.name))
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            schemeName: "TestScheme",
            path: path,
            action: .build,
            derivedDataPath: derivedDataPath.pathString
        )

        // Then — no stray file inside Build/Products.
        let strayGraphPath = buildProductsPath.appending(component: SelectiveTestingGraph.fileName)
        let exists = try await fileSystem.exists(strayGraphPath)
        XCTAssertFalse(
            exists,
            "Did not expect a selective testing graph at \(strayGraphPath.pathString) with no xctestrun sibling"
        )
    }

    /// Pins precedence: `-testProductsPath` wins over `-xctestrun` (same as xcodebuild's own
    /// input-mode precedence). The test proves it by having each graph hold a distinct hash
    /// and asserting the bundle graph's hash is the one uploaded — otherwise a run job could
    /// pair the built products from the bundle with a graph computed for an unrelated
    /// test-run configuration.
    func test_run_testWithoutBuilding_prefersTestProductsPath_overXctestrun_whenBothProvided() async throws {
        // Given — both inputs carry a `selective-testing-graph.json`, with distinct hashes.
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        try JSONEncoder()
            .encode(SelectiveTestingGraph(testTargetHashes: ["MyTests": "bundle-hash"]))
            .write(to: testProductsPath.appending(component: SelectiveTestingGraph.fileName).url)

        let xctestrunDirectory = path.appending(components: "Build", "Products")
        try await fileSystem.makeDirectory(at: xctestrunDirectory)
        let xctestrunPath = xctestrunDirectory.appending(component: "MyApp.xctestrun")
        try Data().write(to: xctestrunPath.url)
        try JSONEncoder()
            .encode(SelectiveTestingGraph(testTargetHashes: ["MyTests": "sibling-hash"]))
            .write(to: xctestrunDirectory.appending(component: SelectiveTestingGraph.fileName).url)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))
        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn(())

        xcResultService.reset()
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(
                TestSummary(
                    testPlanName: nil,
                    status: .passed,
                    duration: nil,
                    testModules: [
                        TestModule(
                            name: "MyTests",
                            status: .passed,
                            duration: 0,
                            testSuites: [],
                            testCases: [
                                TestCase(
                                    name: "testExample",
                                    testSuite: nil,
                                    module: "MyTests",
                                    duration: nil,
                                    status: .passed,
                                    failures: []
                                ),
                            ]
                        ),
                    ]
                )
            )
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))

        // When
        try await AlertController.$current.withValue(AlertController()) {
            try await testRun(
                path: path,
                action: .testWithoutBuilding,
                passthroughXcodeBuildArguments: [
                    "-testProductsPath", testProductsPath.pathString,
                    "-xctestrun", xctestrunPath.pathString,
                ]
            )
        }

        // Then — generator never runs (fast path), and the uploaded hash is the bundle's.
        verify(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .called(0)
        verify(cacheStorage)
            .store(
                .value([CacheStorableItem(name: "MyTests", hash: "bundle-hash"): []]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(1)
    }

    /// Precedence corner case: if `-testProductsPath` is present but has NO sibling graph, we
    /// must NOT silently fall through to a `-xctestrun` sibling graph. xcodebuild would still
    /// run from the testProductsPath input, so consulting the xctestrun's graph would pair
    /// execution with hashes computed for a different test-run configuration.
    func test_run_testWithoutBuilding_fallsBackToGeneration_whenTestProductsPathHasNoGraphEvenIfXctestrunHasOne() async throws {
        // Given — testProductsPath exists but has no `selective-testing-graph.json`. The
        // xctestrun sibling directory does. The fast path must not fire.
        givenGenerator()
        let path = try temporaryPath()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)

        let xctestrunDirectory = path.appending(components: "Build", "Products")
        try await fileSystem.makeDirectory(at: xctestrunDirectory)
        let xctestrunPath = xctestrunDirectory.appending(component: "MyApp.xctestrun")
        try Data().write(to: xctestrunPath.url)
        try JSONEncoder()
            .encode(SelectiveTestingGraph(testTargetHashes: ["MyTests": "sibling-hash"]))
            .write(to: xctestrunDirectory.appending(component: SelectiveTestingGraph.fileName).url)

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (
                    path, .test(workspace: .test(schemes: [.test(name: "TestScheme")])),
                    MapperEnvironment()
                )
            }
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([.test(name: "TestScheme")])

        // When
        try await testRun(
            path: path,
            action: .testWithoutBuilding,
            passthroughXcodeBuildArguments: [
                "-testProductsPath", testProductsPath.pathString,
                "-xctestrun", xctestrunPath.pathString,
            ]
        )

        // Then — generator did run, the sibling graph was ignored.
        verify(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .called(1)
    }

    func test_run_build_writesAllTestPlanNames_whenSchemeHasMultiplePlans() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        let bundleName = "MyApp.xctestproducts"
        let testProductsPath = path.appending(component: bundleName)
        try await fileSystem.makeDirectory(at: testProductsPath)

        let projectPath = path.appending(component: "Project")
        let smokeTestPlanPath = projectPath.appending(components: "TestPlans", "Smoke.xctestplan")
        let regressionTestPlanPath = projectPath.appending(components: "TestPlans", "Regression.xctestplan")
        let testableTarget = TestableTarget(target: TargetReference(projectPath: projectPath, name: "TargetA"))
        let scheme = Scheme.test(
            name: "TestScheme",
            testAction: .test(
                testPlans: [
                    .init(path: smokeTestPlanPath, testTargets: [testableTarget], isDefault: true),
                    .init(path: regressionTestPlanPath, testTargets: [testableTarget], isDefault: false),
                ]
            )
        )
        let graph: Graph = .test(
            workspace: .test(schemes: [.test(name: "App-Workspace")]),
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [.test(name: "TargetA")],
                    schemes: [scheme]
                ),
            ]
        )
        var environment = MapperEnvironment()
        environment.initialGraph = graph
        environment.targetTestHashes = [projectPath: ["TargetA": "hash-a"]]

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, graph, environment)
            }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([scheme])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willProduce { scheme, _, _, _, _, _ in
                GraphTarget.test(target: Target.test(name: scheme.name))
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            schemeName: "TestScheme",
            path: path,
            action: .build,
            passthroughXcodeBuildArguments: ["-testProductsPath", bundleName]
        )

        // Then
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        let writtenGraph: SelectiveTestingGraph = try await fileSystem.readJSONFile(at: graphPath)
        XCTAssertEqual(writtenGraph.attemptedTestPlans.sorted(), ["Regression", "Smoke"])
    }

    func test_run_build_writesOriginalTestPlanNames_whenSelectiveTestingPrunesPlanFromGeneratedScheme() async throws {
        // Given
        givenGenerator()
        let path = try temporaryPath()
        let bundleName = "MyApp.xctestproducts"
        let testProductsPath = path.appending(component: bundleName)
        try await fileSystem.makeDirectory(at: testProductsPath)

        let projectPath = path.appending(component: "Project")
        let smokeTestPlanPath = projectPath.appending(components: "TestPlans", "Smoke.xctestplan")
        let integrationTestPlanPath = projectPath.appending(components: "TestPlans", "IntegrationTestSuite.xctestplan")
        let smokeTarget = TestableTarget(target: TargetReference(projectPath: projectPath, name: "SmokeTests"))
        let integrationTarget = TestableTarget(target: TargetReference(projectPath: projectPath, name: "IntegrationTests"))
        let initialScheme = Scheme.test(
            name: "TestScheme",
            testAction: .test(
                testPlans: [
                    .init(path: smokeTestPlanPath, testTargets: [smokeTarget], isDefault: true),
                    .init(path: integrationTestPlanPath, testTargets: [integrationTarget], isDefault: false),
                ]
            )
        )
        let generatedScheme = Scheme.test(
            name: "TestScheme",
            testAction: .test(
                testPlans: [
                    .init(path: smokeTestPlanPath, testTargets: [smokeTarget], isDefault: true),
                ]
            )
        )
        let initialGraph: Graph = .test(
            workspace: .test(schemes: [.test(name: "App-Workspace")]),
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [.test(name: "SmokeTests"), .test(name: "IntegrationTests")],
                    schemes: [initialScheme]
                ),
            ]
        )
        let generatedGraph: Graph = .test(
            workspace: .test(schemes: [.test(name: "App-Workspace")]),
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: [.test(name: "SmokeTests")],
                    schemes: [generatedScheme]
                ),
            ]
        )
        var environment = MapperEnvironment()
        environment.initialGraph = initialGraph
        environment.targetTestHashes = [
            projectPath: [
                "SmokeTests": "hash-smoke",
                "IntegrationTests": "hash-integration",
            ],
        ]

        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, generatedGraph, environment)
            }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn([generatedScheme])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willProduce { scheme, _, _, _, _, _ in
                GraphTarget.test(target: Target.test(name: scheme.name))
            }
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([])
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject()))

        // When
        try await testRun(
            schemeName: "TestScheme",
            path: path,
            action: .build,
            passthroughXcodeBuildArguments: ["-testProductsPath", bundleName]
        )

        // Then
        let graphPath = testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        let writtenGraph: SelectiveTestingGraph = try await fileSystem.readJSONFile(at: graphPath)
        XCTAssertEqual(writtenGraph.attemptedTestPlans.sorted(), ["IntegrationTestSuite", "Smoke"])
    }

    fileprivate func testRun(
        runId: String = "run-id",
        schemeName: String? = nil,
        clean: Bool = false,
        noUpload: Bool = false,
        configuration: String? = nil,
        path: AbsolutePath,
        deviceName: String? = nil,
        platform: String? = nil,
        osVersion: String? = nil,
        action: XcodeBuildTestAction = .test,
        rosetta: Bool = false,
        skipUiTests: Bool = false,
        skipUnitTests: Bool = false,
        resultBundlePath: AbsolutePath? = nil,
        derivedDataPath: String? = nil,
        retryCount: Int = 0,
        testTargets: [TestIdentifier] = [],
        skipTestTargets: [TestIdentifier] = [],
        testPlanConfiguration: TestPlanConfiguration? = nil,
        generateOnly: Bool = false,
        passthroughXcodeBuildArguments: [String] = [],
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
        mode: TestProcessingMode? = .local
    ) async throws {
        try await RunMetadataStorage.$current.withValue(runMetadataStorage) {
            try await subject.run(
                runId: runId,
                schemeName: schemeName,
                clean: clean,
                noUpload: noUpload,
                configuration: configuration,
                path: path,
                deviceName: deviceName,
                platform: platform,
                osVersion: osVersion,
                action: action,
                rosetta: rosetta,
                skipUITests: skipUiTests,
                skipUnitTests: skipUnitTests,
                resultBundlePath: resultBundlePath,
                derivedDataPath: derivedDataPath,
                retryCount: retryCount,
                testTargets: testTargets,
                skipTestTargets: skipTestTargets,
                testPlanConfiguration: testPlanConfiguration,
                ignoreBinaryCache: false,
                ignoreSelectiveTesting: false,
                generateOnly: generateOnly,
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
                skipQuarantine: skipQuarantine,
                shardReference: shardReference,
                shardPlanId: shardPlanId,
                shardGranularity: shardGranularity,
                shardMin: shardMin,
                shardMax: shardMax,
                shardTotal: shardTotal,
                shardMaxDuration: shardMaxDuration,
                shardIndex: shardIndex,
                shardSkipUpload: shardSkipUpload,
                shardArchivePath: shardArchivePath,
                mode: mode
            )
        }
    }

    // MARK: - inferPlatformDestination

    func test_inferPlatformDestination_returns_nil_for_empty_schemes() {
        let graphTraverser = MockGraphTraversing()
        XCTAssertNil(subject.inferPlatformDestination(schemes: [], graphTraverser: graphTraverser))
    }
}

@Suite(.coverageAttribution)
struct TestServiceShardingTests {
    @Test(.inTemporaryDirectory, .withMockedDependencies(), arguments: [false, true])
    func without_building_restores_context_without_replaying_binary_cache_lookups(sharded: Bool) async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(rootDirectory: path)
        let fileSystem = FileSystem()
        let testProductsPath = path.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        try await fileSystem.writeAsJSON(
            SelectiveTestingGraph(testTargetHashes: ["MyTests": "selective-hash"]),
            at: testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        )
        let selectiveItems: [AbsolutePath: [String: CacheItem]] = [path: [
            "MyTests": .test(name: "MyTests", hash: "selective-hash", source: .remote, cacheCategory: .selectiveTests),
        ]]
        let subhashes: [String: TargetContentHashSubhashes] = ["selective-hash": .test(sources: "sources")]
        let metadata = RunMetadata(
            graph: .test(
                name: "MyApp",
                path: path,
                projects: [path: .test(path: path, name: "Project", targets: [.test(name: "MyTests")])]
            ),
            binaryCacheItems: [path: [
                "MyTests": .test(name: "MyTests", hash: "binary-hash", source: .remote, cacheCategory: .binaries),
            ]],
            selectiveTestingCacheItems: selectiveItems,
            targetContentHashSubhashes: subhashes,
            buildRunId: "BUILD-RUN-ID"
        )
        try await fileSystem.writeAsJSON(metadata, at: testProductsPath.appending(component: RunMetadata.fileName))

        if sharded {
            given(fixture.shardService)
                .shard(
                    shardIndex: .any,
                    fullHandle: .any,
                    serverURL: .any,
                    reference: .any,
                    shardPlanId: .any,
                    testProductsPath: .any,
                    testProductsArchivePath: .any
                )
                .willReturn(Shard(
                    reference: "ref",
                    shardPlanId: "plan-123",
                    testProductsPath: testProductsPath,
                    testIdentifiers: ["MyTests"],
                    skipTestIdentifiers: [],
                    modules: ["MyTests"],
                    selectiveTestingGraph: nil
                ))
        }

        try await AlertController.$current.withValue(AlertController()) {
            try await fixture.run(path: path, shardIndex: sharded ? 0 : nil, testProductsPath: testProductsPath)
        }

        #expect(await fixture.runMetadataStorage.buildRunId == "BUILD-RUN-ID")
        #expect(await fixture.runMetadataStorage.binaryCacheItems.isEmpty)
        #expect(await fixture.runMetadataStorage.selectiveTestingCacheItems == selectiveItems)
        #expect(await fixture.runMetadataStorage.targetContentHashSubhashes == subhashes)
        #expect(await fixture.runMetadataStorage.graph?.name == "MyApp")
        #expect(await fixture.runMetadataStorage.graph?.projects[path]?.name == "Project")
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func without_building_from_a_bundle_restores_the_builds_requested_identifiers() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(rootDirectory: temporaryDirectory)
        let fileSystem = FileSystem()
        let testProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        try await fileSystem.writeAsJSON(
            SelectiveTestingGraph(
                testTargetHashes: [:],
                requestedTestIdentifiers: ["AppUITests/CartA11yTests"]
            ),
            at: testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        )

        try await AlertController.$current.withValue(AlertController()) {
            try await fixture.run(path: temporaryDirectory, testProductsPath: testProductsPath)
        }

        verify(fixture.xcodebuildController)
            .run(arguments: .matching { arguments in
                arguments.containsConsecutive("-only-testing", "AppUITests/CartA11yTests")
            })
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func without_building_from_a_bundle_fails_when_the_request_cannot_run() async throws {
        // Asking for a suite the products were not built for is a misconfigured pipeline. Running
        // unrestricted would run everything, and finishing quietly would report a pass for tests
        // that never ran.
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(rootDirectory: temporaryDirectory)
        let fileSystem = FileSystem()
        let testProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        try await fileSystem.writeAsJSON(
            SelectiveTestingGraph(
                testTargetHashes: [:],
                requestedTestIdentifiers: ["AppUITests/CartA11yTests"]
            ),
            at: testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        )

        await #expect(throws: TestServiceError.self) {
            try await AlertController.$current.withValue(AlertController()) {
                try await fixture.run(
                    path: temporaryDirectory,
                    testProductsPath: testProductsPath,
                    testTargets: [try TestIdentifier(target: "AppUITests", class: "OnboardingFlowTests")]
                )
            }
        }

        verify(fixture.xcodebuildController)
            .run(arguments: .any)
            .called(0)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func without_building_from_a_bundle_runs_only_the_requested_targets_selective_testing_built() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(rootDirectory: temporaryDirectory)
        let fileSystem = FileSystem()
        let testProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        try await fileSystem.writeAsJSON(
            SelectiveTestingGraph(
                testTargetHashes: [:],
                requestedTestIdentifiers: ["AppTests", "CachedTests", "CoreTests"],
                builtTestTargetNames: ["AppTests", "CoreTests"]
            ),
            at: testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        )

        try await AlertController.$current.withValue(AlertController()) {
            try await fixture.run(path: temporaryDirectory, testProductsPath: testProductsPath)
        }

        verify(fixture.xcodebuildController)
            .run(arguments: .matching { arguments in
                arguments.containsConsecutive("-only-testing", "AppTests")
                    && arguments.containsConsecutive("-only-testing", "CoreTests")
                    && !arguments.containsConsecutive("-only-testing", "CachedTests")
            })
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func without_building_from_a_bundle_skips_execution_when_selective_testing_built_none_of_the_requested_targets(
    ) async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(rootDirectory: temporaryDirectory)
        let fileSystem = FileSystem()
        let testProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        try await fileSystem.writeAsJSON(
            SelectiveTestingGraph(
                testTargetHashes: [:],
                requestedTestIdentifiers: ["AppTests", "CachedTests"],
                builtTestTargetNames: ["AppTests"]
            ),
            at: testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        )

        try await AlertController.$current.withValue(AlertController()) {
            try await fixture.run(
                path: temporaryDirectory,
                testProductsPath: testProductsPath,
                testTargets: [try TestIdentifier(target: "CachedTests")]
            )
        }

        verify(fixture.xcodebuildController)
            .run(arguments: .any)
            .called(0)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func without_building_from_a_bundle_narrows_the_builds_targets_to_the_passthrough_only_testing() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(rootDirectory: temporaryDirectory)
        let fileSystem = FileSystem()
        let testProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        try await fileSystem.writeAsJSON(
            SelectiveTestingGraph(
                testTargetHashes: [:],
                requestedTestIdentifiers: ["AppTests", "CachedTests"],
                builtTestTargetNames: ["AppTests"]
            ),
            at: testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        )

        try await AlertController.$current.withValue(AlertController()) {
            try await fixture.run(
                path: temporaryDirectory,
                testProductsPath: testProductsPath,
                passthroughXcodeBuildArguments: [
                    "-only-testing:AppTests/CartTests/testAdd",
                    "-only-testing", "CachedTests/ProfileTests",
                ]
            )
        }

        verify(fixture.xcodebuildController)
            .run(arguments: .matching { arguments in
                arguments.filter { $0.hasPrefix("-only-testing") }.count == 1
                    && arguments.containsConsecutive("-only-testing", "AppTests/CartTests/testAdd")
            })
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func without_building_narrows_a_module_shard_to_the_requested_suites() async throws {
        // A module-granularity shard selects the whole test target. Its identifier and the run's
        // `--test-targets` would both go out as `-only-testing`, which xcodebuild runs the union of,
        // so the shard ran the whole module however narrow the request was.
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(rootDirectory: temporaryDirectory)
        let extractedTestProductsPath = temporaryDirectory.appending(component: "Extracted.xctestproducts")
        try await FileSystem().makeDirectory(at: extractedTestProductsPath)

        given(fixture.shardService)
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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppUITests"],
                    skipTestIdentifiers: [],
                    modules: ["AppUITests"],
                    selectiveTestingGraph: nil
                )
            )

        try await AlertController.$current.withValue(AlertController()) {
            try await fixture.run(
                path: temporaryDirectory,
                shardIndex: 0,
                testTargets: [try TestIdentifier(target: "AppUITests", class: "CartA11yTests")]
            )
        }

        verify(fixture.xcodebuildController)
            .run(arguments: .matching { arguments in
                arguments.containsConsecutive("-only-testing", "AppUITests/CartA11yTests")
                    && !arguments.containsConsecutive("-only-testing", "AppUITests")
            })
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func without_building_restores_the_builds_requested_identifiers_from_the_products() async throws {
        // The runner is a separate job that repeats nothing from the build command, and xcodebuild
        // records a command-line `-only-testing` nowhere in the products, so the build's restriction
        // has to travel with them.
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(rootDirectory: temporaryDirectory)
        let fileSystem = FileSystem()
        let extractedTestProductsPath = temporaryDirectory.appending(component: "Extracted.xctestproducts")
        try await fileSystem.makeDirectory(at: extractedTestProductsPath)

        given(fixture.shardService)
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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppUITests"],
                    skipTestIdentifiers: [],
                    modules: ["AppUITests"],
                    selectiveTestingGraph: SelectiveTestingGraph(
                        testTargetHashes: [:],
                        requestedTestIdentifiers: ["AppUITests/CartA11yTests"]
                    )
                )
            )

        try await AlertController.$current.withValue(AlertController()) {
            try await fixture.run(path: temporaryDirectory, shardIndex: 0)
        }

        verify(fixture.xcodebuildController)
            .run(arguments: .matching { arguments in
                arguments.containsConsecutive("-only-testing", "AppUITests/CartA11yTests")
                    && !arguments.containsConsecutive("-only-testing", "AppUITests")
            })
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func without_building_finishes_early_and_cleans_up_when_a_shard_holds_nothing_requested() async throws {
        // Running a shard with no `-only-testing` at all would run everything, so a shard left
        // holding nothing has to run nothing. Its downloaded products go with it, otherwise repeated
        // filtered runs pile them up on a persistent runner.
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(rootDirectory: temporaryDirectory)
        let fileSystem = FileSystem()
        let extractedTestProductsPath = temporaryDirectory.appending(component: "Extracted.xctestproducts")
        try await fileSystem.makeDirectory(at: extractedTestProductsPath)

        given(fixture.shardService)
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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppUITests/OnboardingFlowTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppUITests"],
                    selectiveTestingGraph: nil
                )
            )

        try await AlertController.$current.withValue(AlertController()) {
            try await fixture.run(
                path: temporaryDirectory,
                shardIndex: 0,
                testTargets: [try TestIdentifier(target: "AppUITests", class: "CartA11yTests")]
            )
        }

        verify(fixture.xcodebuildController)
            .run(arguments: .any)
            .called(0)
        #expect(try await fileSystem.exists(extractedTestProductsPath) == false)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func without_building_narrows_a_shard_to_the_passthrough_only_testing() async throws {
        // A passthrough `-only-testing` reaching xcodebuild next to the shard's would run their union,
        // so a shard narrowed to a single test ran the whole module.
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(rootDirectory: temporaryDirectory)
        let extractedTestProductsPath = temporaryDirectory.appending(component: "Extracted.xctestproducts")
        try await FileSystem().makeDirectory(at: extractedTestProductsPath)
        given(fixture.shardService)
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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppTests", "CoreTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppTests", "CoreTests"],
                    selectiveTestingGraph: nil
                )
            )

        try await AlertController.$current.withValue(AlertController()) {
            try await fixture.run(
                path: temporaryDirectory,
                shardIndex: 0,
                passthroughXcodeBuildArguments: [
                    "-only-testing:AppTests/CartTests/testAdd",
                    "-only-testing", "ProfileTests",
                ]
            )
        }

        verify(fixture.xcodebuildController)
            .run(arguments: .matching { arguments in
                arguments.filter { $0.hasPrefix("-only-testing") }.count == 1
                    && arguments.containsConsecutive("-only-testing", "AppTests/CartTests/testAdd")
            })
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func without_building_finishes_early_when_a_shard_holds_none_of_the_passthrough_only_testing() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(rootDirectory: temporaryDirectory)
        let extractedTestProductsPath = temporaryDirectory.appending(component: "Extracted.xctestproducts")
        try await FileSystem().makeDirectory(at: extractedTestProductsPath)
        given(fixture.shardService)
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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppTests"],
                    selectiveTestingGraph: nil
                )
            )

        try await AlertController.$current.withValue(AlertController()) {
            try await fixture.run(
                path: temporaryDirectory,
                shardIndex: 0,
                passthroughXcodeBuildArguments: ["-only-testing:CoreTests/ParserTests"]
            )
        }

        verify(fixture.xcodebuildController)
            .run(arguments: .any)
            .called(0)
    }

    @Test(
        .inTemporaryDirectory,
        .withMockedDependencies(),
        arguments: [
            (onlyTesting: "-only-testing:AppTests", storesHash: true),
            (onlyTesting: "-only-testing:AppTests/CartTests", storesHash: false),
        ]
    )
    func without_building_stores_selective_testing_hashes_only_for_targets_a_shard_ran_whole(
        onlyTesting: String,
        storesHash: Bool
    ) async throws {
        // A target that passed a narrowed run passed only the tests that ran. Storing its hash would
        // let selective testing skip the rest of it next time.
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(
            rootDirectory: temporaryDirectory,
            testSummary: TestSummary(
                testPlanName: nil,
                status: .passed,
                duration: nil,
                testModules: [
                    TestModule(
                        name: "AppTests",
                        status: .passed,
                        duration: 0,
                        testSuites: [],
                        testCases: [
                            TestCase(
                                name: "testAdd",
                                testSuite: "CartTests",
                                module: "AppTests",
                                duration: nil,
                                status: .passed,
                                failures: []
                            ),
                        ]
                    ),
                ]
            )
        )
        let extractedTestProductsPath = temporaryDirectory.appending(component: "Extracted.xctestproducts")
        try await FileSystem().makeDirectory(at: extractedTestProductsPath)
        given(fixture.shardService)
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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppTests"],
                    selectiveTestingGraph: SelectiveTestingGraph(testTargetHashes: ["AppTests": "app-hash"])
                )
            )

        try await AlertController.$current.withValue(AlertController()) {
            try await fixture.run(
                path: temporaryDirectory,
                shardIndex: 0,
                passthroughXcodeBuildArguments: [onlyTesting]
            )
        }

        verify(fixture.cacheStorage)
            .store(
                .value([CacheStorableItem(name: "AppTests", hash: "app-hash"): []]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(storesHash ? 1 : 0)
    }

    @Test(
        .inTemporaryDirectory,
        .withMockedDependencies(),
        arguments: [
            // Coverage skipped one of AppTests' tests through the skip file and the other passed.
            (skippedTests: [SkippedTest(module: "AppTests", suite: "CartTests", name: "testRemove")], shardPasses: true),
            // Coverage skipped NetworkTests whole, so the shard ran AppTests alone.
            (skippedTests: [SkippedTest(module: "NetworkTests", suite: nil, name: nil)], shardPasses: true),
            // A failed shard stores nothing for a module coverage skipped whole.
            (skippedTests: [SkippedTest(module: "NetworkTests", suite: nil, name: nil)], shardPasses: false),
        ]
    )
    func without_building_stores_selective_testing_hashes_for_tests_coverage_skipped(
        skippedTests: [SkippedTest],
        shardPasses: Bool
    ) async throws {
        // Tests coverage-based selection skipped are verified at the target's hash, so a target is
        // stored once every one of its tests passed or was skipped by coverage.
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(
            rootDirectory: temporaryDirectory,
            testSummary: TestSummary(
                testPlanName: nil,
                status: .passed,
                duration: nil,
                testModules: [
                    TestModule(
                        name: "AppTests",
                        status: .passed,
                        duration: 0,
                        testSuites: [],
                        testCases: [
                            TestCase(
                                name: "testAdd",
                                testSuite: "CartTests",
                                module: "AppTests",
                                duration: nil,
                                status: .passed,
                                failures: []
                            ),
                        ]
                    ),
                ]
            )
        )
        let extractedTestProductsPath = temporaryDirectory.appending(component: "Extracted.xctestproducts")
        try await FileSystem().makeDirectory(at: extractedTestProductsPath)
        given(fixture.shardService)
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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppTests"],
                    selectiveTestingGraph: SelectiveTestingGraph(
                        testTargetHashes: ["AppTests": "app-hash", "NetworkTests": "network-hash"]
                    ),
                    skippedTests: skippedTests
                )
            )
        if !shardPasses {
            fixture.xcodebuildController.reset()
            given(fixture.xcodebuildController)
                .run(arguments: .any)
                .willThrow(TestError("xcodebuild failed"))
        }

        await AlertController.$current.withValue(AlertController()) {
            _ = try? await fixture.run(path: temporaryDirectory, shardIndex: 0)
        }

        let skippedWhole = skippedTests.contains { $0.suite == nil }
        let expected: [CacheStorableItem: [AbsolutePath]] = switch (skippedWhole, shardPasses) {
        case (false, _): [CacheStorableItem(name: "AppTests", hash: "app-hash"): []]
        case (true, true): [
                CacheStorableItem(name: "AppTests", hash: "app-hash"): [],
                CacheStorableItem(name: "NetworkTests", hash: "network-hash"): [],
            ]
        // AppTests passed in the result bundle, but nothing vouches for NetworkTests.
        case (true, false): [CacheStorableItem(name: "AppTests", hash: "app-hash"): []]
        }
        verify(fixture.cacheStorage)
            .store(.value(expected), cacheCategory: .value(.selectiveTests))
            .called(1)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func without_building_passes_shard_plan_and_archive_path_to_shard_service() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceShardingFixture(rootDirectory: temporaryDirectory)
        let shardArchivePath = temporaryDirectory.appending(component: "bundle.aar")
        let extractedTestProductsPath = temporaryDirectory.appending(component: "Extracted.xctestproducts")
        try await FileSystem().makeDirectory(at: extractedTestProductsPath)

        given(fixture.shardService)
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
                    testProductsPath: extractedTestProductsPath,
                    testIdentifiers: ["AppTests"],
                    skipTestIdentifiers: [],
                    modules: ["AppTests"],
                    selectiveTestingGraph: nil
                )
            )

        try await AlertController.$current.withValue(AlertController()) {
            try await fixture.run(
                path: temporaryDirectory,
                shardPlanId: "plan-123",
                shardIndex: 1,
                shardArchivePath: shardArchivePath
            )
        }

        verify(fixture.shardService)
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
}

private struct TestServiceShardingFixture {
    let shardService = MockShardServicing()
    let xcodebuildController = MockXcodeBuildControlling()
    let cacheStorage = MockCacheStoring()

    let runMetadataStorage = RunMetadataStorage()
    private let subject: TestService

    init(rootDirectory: AbsolutePath, testSummary: TestSummary? = nil) {
        let cacheStorageFactory = MockCacheStorageFactorying()
        let cacheDirectoriesProvider = MockCacheDirectoriesProviding()
        let configLoader = MockConfigLoading()
        let xcodeBuildArgumentParser = MockXcodeBuildArgumentParsing()
        let serverEnvironmentService = MockServerEnvironmentServicing()
        let xcResultService = MockXCResultServicing()
        let gitController = MockGitControlling()
        let rootDirectoryLocator = MockRootDirectoryLocating()

        given(cacheStorageFactory)
            .cacheLocalStorage()
            .willReturn(cacheStorage)
        given(cacheDirectoriesProvider)
            .cacheDirectory(for: .value(.runs))
            .willReturn(rootDirectory)
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))
        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(.test(destination: nil))
        given(serverEnvironmentService)
            .url(configServerURL: .any)
            .willReturn(URL(string: "https://tuist.dev")!)
        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn()
        given(cacheStorage)
            .store(.any, cacheCategory: .any)
            .willReturn([])
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(testSummary)
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))
        given(gitController)
            .isInGitRepository(workingDirectory: .any)
            .willReturn(false)
        given(rootDirectoryLocator)
            .locate(from: .any)
            .willReturn(rootDirectory)

        subject = TestService(
            cacheStorageFactory: cacheStorageFactory,
            xcodebuildController: xcodebuildController,
            cacheDirectoriesProvider: cacheDirectoriesProvider,
            configLoader: configLoader,
            xcResultService: xcResultService,
            xcodeBuildArgumentParser: xcodeBuildArgumentParser,
            gitController: gitController,
            rootDirectoryLocator: rootDirectoryLocator,
            serverEnvironmentService: serverEnvironmentService,
            shardService: shardService,
            uploadBuildRunService: nil
        )
    }

    func run(
        path: AbsolutePath,
        shardPlanId: String? = nil,
        shardIndex: Int? = nil,
        shardArchivePath: AbsolutePath? = nil,
        testProductsPath: AbsolutePath? = nil,
        testTargets: [TestIdentifier] = [],
        passthroughXcodeBuildArguments: [String] = []
    ) async throws {
        try await RunMetadataStorage.$current.withValue(runMetadataStorage) {
            try await subject.run(
                runId: "run-id",
                schemeName: nil,
                clean: false,
                noUpload: true,
                configuration: nil,
                path: path,
                deviceName: nil,
                platform: nil,
                osVersion: nil,
                action: .testWithoutBuilding,
                rosetta: false,
                skipUITests: false,
                skipUnitTests: false,
                resultBundlePath: nil,
                derivedDataPath: nil,
                retryCount: 0,
                testTargets: testTargets,
                skipTestTargets: [],
                testPlanConfiguration: nil,
                ignoreBinaryCache: false,
                ignoreSelectiveTesting: false,
                generateOnly: false,
                passthroughXcodeBuildArguments: (testProductsPath.map { ["-testProductsPath", $0.pathString] } ?? [])
                    + passthroughXcodeBuildArguments,
                skipQuarantine: true,
                shardPlanId: shardPlanId,
                shardIndex: shardIndex,
                shardArchivePath: shardArchivePath,
                mode: .off
            )
        }
    }
}

@Suite(.coverageAttribution)
struct TestServiceSchemePlanningTests {
    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func run_with_passthrough_destination_validates_explicit_platform() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceSchemePlanningFixture(
            scenario: SchemePlanningScenario(rootDirectory: temporaryDirectory)
        )

        await #expect(throws: UnsupportedPlatformError.self) {
            try await fixture.run(
                path: temporaryDirectory,
                platform: "unsupported",
                passthroughXcodeBuildArguments: ["-destination", "id=device-id"]
            )
        }
    }

    @Test
    func resolvePlatform_ignores_pre_action_targets() throws {
        let projectPath = try AbsolutePath(validating: "/Project")
        let app = Target.test(name: "App", destinations: .iOS)
        let tests = Target.test(
            name: "BaseTests",
            destinations: [.iPhone, .mac],
            product: .unitTests
        )
        let codegenTool = Target.test(name: "CodegenTool", destinations: .macOS)
        let appReference = TargetReference(projectPath: projectPath, name: app.name)
        let testsReference = TargetReference(projectPath: projectPath, name: tests.name)
        let codegenToolReference = TargetReference(projectPath: projectPath, name: codegenTool.name)
        let scheme = Scheme.test(
            name: "iOS",
            buildAction: .test(
                targets: [appReference, testsReference],
                preActions: [
                    ExecutionAction(
                        title: "Generate code",
                        scriptText: "generate-code",
                        target: codegenToolReference,
                        shellPath: "/bin/sh"
                    ),
                ]
            ),
            testAction: .test(targets: [.test(target: testsReference)]),
            runAction: nil,
            archiveAction: nil,
            profileAction: nil
        )
        let graphTraverser = GraphTraverser(
            graph: .test(
                path: projectPath,
                projects: [
                    projectPath: .test(
                        path: projectPath,
                        targets: [app, tests, codegenTool],
                        schemes: [scheme]
                    ),
                ]
            )
        )
        let graphTarget = try #require(
            graphTraverser.target(path: projectPath, name: tests.name)
        )

        let platform = TestService.resolvePlatform(
            for: graphTarget,
            scheme: scheme,
            testActionTargets: [testsReference],
            graphTraverser: graphTraverser
        )

        #expect(platform == .iOS)
    }

    @Test
    func resolvePlatform_uses_selected_test_plan_targets() throws {
        let projectPath = try AbsolutePath(validating: "/Project")
        let tests = Target.test(
            name: "BaseTests",
            destinations: [.iPhone, .mac],
            product: .unitTests
        )
        let iosTests = Target.test(
            name: "iOSTests",
            destinations: .iOS,
            product: .unitTests
        )
        let testsReference = TargetReference(projectPath: projectPath, name: tests.name)
        let iosTestsReference = TargetReference(projectPath: projectPath, name: iosTests.name)
        let scheme = Scheme.test(
            name: "SelectedPlan",
            buildAction: .test(targets: [testsReference]),
            testAction: .test(
                targets: [],
                testPlans: [
                    TestPlan(
                        path: projectPath.appending(component: "SelectedPlan.xctestplan"),
                        testTargets: [
                            .test(target: testsReference),
                            .test(target: iosTestsReference),
                        ],
                        isDefault: false
                    ),
                ]
            ),
            runAction: nil,
            archiveAction: nil,
            profileAction: nil
        )
        let graphTraverser = GraphTraverser(
            graph: .test(
                path: projectPath,
                projects: [
                    projectPath: .test(
                        path: projectPath,
                        targets: [tests, iosTests],
                        schemes: [scheme]
                    ),
                ]
            )
        )
        let graphTarget = try #require(
            graphTraverser.target(path: projectPath, name: tests.name)
        )
        let selectedPlan = try #require(scheme.testAction?.testPlans?.first)

        let platform = TestService.resolvePlatform(
            for: graphTarget,
            scheme: scheme,
            testActionTargets: selectedPlan.testTargets.map(\.target),
            graphTraverser: graphTraverser
        )

        #expect(platform == .iOS)
    }

    @Test
    func resolvePlatform_leaves_multi_platform_test_target_ambiguous_without_a_scheme_constraint() throws {
        let projectPath = try AbsolutePath(validating: "/Project")
        let tests = Target.test(
            name: "BaseTests",
            destinations: [.iPhone, .mac],
            product: .unitTests
        )
        let testsReference = TargetReference(projectPath: projectPath, name: tests.name)
        let scheme = Scheme.test(
            name: "AllPlatforms",
            buildAction: .test(targets: [testsReference]),
            testAction: .test(targets: [.test(target: testsReference)]),
            runAction: nil,
            archiveAction: nil,
            profileAction: nil
        )
        let graphTraverser = GraphTraverser(
            graph: .test(
                path: projectPath,
                projects: [
                    projectPath: .test(
                        path: projectPath,
                        targets: [tests],
                        schemes: [scheme]
                    ),
                ]
            )
        )
        let graphTarget = try #require(
            graphTraverser.target(path: projectPath, name: tests.name)
        )

        let platform = TestService.resolvePlatform(
            for: graphTarget,
            scheme: scheme,
            testActionTargets: [testsReference],
            graphTraverser: graphTraverser
        )

        #expect(platform == nil)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func run_uses_the_workspace_scheme_for_mixed_hosted_and_hostless_tests() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let scenario = SchemePlanningScenario(rootDirectory: temporaryDirectory)
        let fixture = TestServiceSchemePlanningFixture(scenario: scenario)
        let resultBundlePath = temporaryDirectory.appending(component: "result.xcresult")
        let derivedDataPath = temporaryDirectory.appending(component: "DerivedData")

        try await fixture.run(
            path: temporaryDirectory,
            resultBundlePath: resultBundlePath,
            derivedDataPath: derivedDataPath
        )

        #expect(fixture.testRuns == [
            CapturedTestRun(
                scheme: "Sample-Workspace",
                action: .test,
                testTargets: [],
                resultBundlePath: resultBundlePath,
                derivedDataPath: derivedDataPath
            ),
        ])
    }

    /// A testable disabled in the workspace scheme drops out of scheme planning entirely. Here the
    /// only hostless test target is the skipped one, so what remains is uniformly hosted, the
    /// scheme no longer counts as mixed, and it is run whole instead of being split per target —
    /// one invocation rather than two. Splitting on account of a target xcodebuild will not run
    /// would only cost an extra invocation and result bundle.
    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func run_ignores_skipped_testables_when_splitting_mixed_schemes() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let scenario = SchemePlanningScenario(
            rootDirectory: temporaryDirectory,
            skipFeatureTestsInWorkspaceScheme: true
        )
        let fixture = TestServiceSchemePlanningFixture(scenario: scenario)
        let resultBundlePath = temporaryDirectory.appending(component: "result.xcresult")
        let derivedDataPath = temporaryDirectory.appending(component: "DerivedData")

        try await fixture.run(
            path: temporaryDirectory,
            resultBundlePath: resultBundlePath,
            derivedDataPath: derivedDataPath
        )

        #expect(fixture.testRuns == [
            CapturedTestRun(
                scheme: "Sample-Workspace",
                action: .test,
                testTargets: [],
                resultBundlePath: resultBundlePath,
                derivedDataPath: derivedDataPath
            ),
        ])
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func run_without_building_preserves_the_workspace_build_layout() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let scenario = SchemePlanningScenario(
            rootDirectory: temporaryDirectory,
            includeHostlessTargetWithoutScheme: true
        )
        let fixture = TestServiceSchemePlanningFixture(scenario: scenario)
        let derivedDataPath = temporaryDirectory.appending(component: "DerivedData")

        try await fixture.run(
            path: temporaryDirectory,
            action: .testWithoutBuilding,
            derivedDataPath: derivedDataPath
        )

        #expect(fixture.testRuns == [
            CapturedTestRun(
                scheme: "Sample-Workspace",
                action: .testWithoutBuilding,
                testTargets: [],
                resultBundlePath: nil,
                derivedDataPath: derivedDataPath
            ),
        ])
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func run_without_building_with_xctestrun_forwards_selected_test_targets() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceSchemePlanningFixture(
            scenario: SchemePlanningScenario(rootDirectory: temporaryDirectory)
        )

        try await fixture.run(
            path: temporaryDirectory,
            action: .testWithoutBuilding,
            passthroughXcodeBuildArguments: ["-xctestrun", "/tmp/Sample.xctestrun"]
        )

        #expect(fixture.testRuns == [
            CapturedTestRun(
                scheme: "Sample-Workspace",
                action: .testWithoutBuilding,
                testTargets: [
                    try TestIdentifier(target: "AppTests"),
                    try TestIdentifier(target: "AppSnapshotTests"),
                    try TestIdentifier(target: "FeatureTests"),
                ],
                resultBundlePath: nil,
                derivedDataPath: nil
            ),
        ])
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func run_excludes_passthrough_skips_from_invocations_and_hashes() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let scenario = SchemePlanningScenario(rootDirectory: temporaryDirectory)
        let fixture = TestServiceSchemePlanningFixture(scenario: scenario)

        try await fixture.run(
            path: temporaryDirectory,
            passthroughXcodeBuildArguments: [
                "-skip-testing:AppSnapshotTests",
                "-skip-testing:FeatureTests",
            ]
        )

        #expect(fixture.testRuns == [
            CapturedTestRun(
                scheme: "Sample-Workspace",
                action: .test,
                testTargets: [],
                resultBundlePath: nil,
                derivedDataPath: nil
            ),
        ])
        verify(fixture.cacheStorage)
            .store(
                .value([CacheStorableItem(name: "AppTests", hash: "app-tests-hash"): []]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(1)
        verify(fixture.cacheStorage)
            .store(
                .value([CacheStorableItem(name: "AppSnapshotTests", hash: "app-snapshot-tests-hash"): []]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(0)
        verify(fixture.cacheStorage)
            .store(
                .value([CacheStorableItem(name: "FeatureTests", hash: "feature-tests-hash"): []]),
                cacheCategory: .value(.selectiveTests)
            )
            .called(0)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies(), arguments: [
        TestHashStorageCase(
            passthroughXcodeBuildArguments: ["-only-testing:AppTests"],
            storedTargetNames: ["AppTests"]
        ),
        TestHashStorageCase(
            passthroughXcodeBuildArguments: ["-only-testing", "AppTests/SomeClass"],
            storedTargetNames: []
        ),
        TestHashStorageCase(
            passthroughXcodeBuildArguments: ["-only-testing:AppTests/Outer/Inner/nested()"],
            storedTargetNames: []
        ),
        TestHashStorageCase(
            testTargets: ["AppTests/SomeClass", "FeatureTests"],
            storedTargetNames: ["FeatureTests"]
        ),
        TestHashStorageCase(
            testTargets: ["AppTests", "FeatureTests"],
            passthroughXcodeBuildArguments: ["-only-testing:AppTests/Outer/Inner"],
            storedTargetNames: ["FeatureTests"]
        ),
    ])
    func run_stores_only_the_hashes_of_test_targets_run_in_full(_ testCase: TestHashStorageCase) async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceSchemePlanningFixture(
            scenario: SchemePlanningScenario(rootDirectory: temporaryDirectory)
        )
        let hashes = [
            "AppTests": "app-tests-hash",
            "AppSnapshotTests": "app-snapshot-tests-hash",
            "FeatureTests": "feature-tests-hash",
        ]

        try await fixture.run(
            path: temporaryDirectory,
            testTargets: try testCase.testTargets.map { try TestIdentifier(string: $0) },
            passthroughXcodeBuildArguments: testCase.passthroughXcodeBuildArguments
        )

        if testCase.storedTargetNames.isEmpty {
            verify(fixture.cacheStorage)
                .store(.any, cacheCategory: .value(.selectiveTests))
                .called(0)
        } else {
            let storedItems = testCase.storedTargetNames.reduce(into: [CacheStorableItem: [AbsolutePath]]()) {
                $0[CacheStorableItem(name: $1, hash: hashes[$1]!)] = []
            }
            verify(fixture.cacheStorage)
                .store(.value(storedItems), cacheCategory: .value(.selectiveTests))
                .called(1)
            verify(fixture.cacheStorage)
                .store(.any, cacheCategory: .value(.selectiveTests))
                .called(1)
        }
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func run_warns_without_failing_when_test_hashes_fail_to_upload() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceSchemePlanningFixture(
            scenario: SchemePlanningScenario(rootDirectory: temporaryDirectory)
        )
        fixture.cacheStorage.reset()
        given(fixture.cacheStorage)
            .store(.any, cacheCategory: .any)
            .willProduce { items, _ in
                throw CacheUploadError(failures: items.keys.map {
                    CacheUploadFailure(item: $0, reason: "request timed out")
                })
            }

        try await fixture.run(path: temporaryDirectory)

        #expect(AlertController.current.warnings().map { $0.message.plain() }.sorted() == [
            "Failed to upload AppSnapshotTests with hash app-snapshot-tests-hash: request timed out",
            "Failed to upload AppTests with hash app-tests-hash: request timed out",
            "Failed to upload FeatureTests with hash feature-tests-hash: request timed out",
        ])
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func run_with_explicit_test_target_filters_the_workspace_scheme() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let scenario = SchemePlanningScenario(rootDirectory: temporaryDirectory)
        let passthroughDerivedDataPath = temporaryDirectory.appending(component: "PassedDerivedData")
        let fixture = TestServiceSchemePlanningFixture(scenario: scenario)

        try await fixture.run(
            path: temporaryDirectory,
            testTargets: [try TestIdentifier(target: "FeatureTests")],
            passthroughXcodeBuildArguments: [
                "-derivedDataPath", passthroughDerivedDataPath.pathString,
            ]
        )

        #expect(fixture.testRuns == [
            CapturedTestRun(
                scheme: "Sample-Workspace",
                action: .test,
                testTargets: [try TestIdentifier(target: "FeatureTests")],
                resultBundlePath: nil,
                derivedDataPath: nil
            ),
        ])
    }
}

private struct SchemePlanningScenario {
    let graph: Graph
    let mapperEnvironment: MapperEnvironment
    let rootDirectory: AbsolutePath
    let testableSchemes: [Scheme]
    let workspaceScheme: Scheme

    init(
        rootDirectory: AbsolutePath,
        includeHostlessTargetWithoutScheme: Bool = false,
        skipFeatureTestsInWorkspaceScheme: Bool = false
    ) {
        self.rootDirectory = rootDirectory
        let appProjectPath = rootDirectory.appending(component: "App")
        let featureProjectPath = rootDirectory.appending(component: "Feature")
        let orphanProjectPath = rootDirectory.appending(component: "Orphan")
        let app = Target.test(name: "App", product: .app)
        let appTests = Target.test(name: "AppTests", product: .unitTests)
        let appSnapshotTests = Target.test(name: "AppSnapshotTests", product: .unitTests)
        let feature = Target.test(name: "Feature", product: .framework)
        let featureTests = Target.test(name: "FeatureTests", product: .unitTests)
        let orphan = Target.test(name: "Orphan", product: .framework)
        let orphanTests = Target.test(name: "OrphanTests", product: .unitTests)
        let appReference = TargetReference(projectPath: appProjectPath, name: app.name)
        let featureReference = TargetReference(projectPath: featureProjectPath, name: feature.name)
        let appTestsReference = TargetReference(projectPath: appProjectPath, name: appTests.name)
        let appSnapshotTestsReference = TargetReference(projectPath: appProjectPath, name: appSnapshotTests.name)
        let featureTestsReference = TargetReference(projectPath: featureProjectPath, name: featureTests.name)
        let orphanTestsReference = TargetReference(projectPath: orphanProjectPath, name: orphanTests.name)
        let appTestsScheme = Scheme.test(
            name: "AppTests",
            buildAction: .test(targets: [appReference]),
            testAction: .test(targets: [.test(target: appTestsReference)])
        )
        let appSnapshotTestsScheme = Scheme.test(
            name: "AppSnapshotTests",
            buildAction: .test(targets: [appReference]),
            testAction: .test(targets: [.test(target: appSnapshotTestsReference)])
        )
        let appAggregateScheme = Scheme.test(
            name: "App-Aggregate",
            testAction: .test(
                targets: [
                    .test(target: appTestsReference),
                    .test(target: appSnapshotTestsReference),
                ]
            )
        )
        let featureScheme = Scheme.test(
            name: "FeatureTests",
            buildAction: .test(targets: [featureReference]),
            testAction: .test(targets: [.test(target: featureTestsReference)]),
            runAction: nil,
            archiveAction: nil,
            profileAction: nil
        )
        let featureSchemeWithAppBuildContext = Scheme.test(
            name: "FeatureTests-WithApp",
            buildAction: .test(targets: [appReference]),
            testAction: .test(targets: [.test(target: featureTestsReference)]),
            runAction: nil,
            archiveAction: nil,
            profileAction: nil
        )
        let allModulesScheme = Scheme.test(
            name: "AllModules",
            testAction: .test(
                targets: [
                    .test(target: appTestsReference),
                    .test(target: appSnapshotTestsReference),
                    .test(target: featureTestsReference),
                ]
            )
        )
        var workspaceTestTargets: [TestableTarget] = [
            .test(target: appTestsReference),
            .test(target: appSnapshotTestsReference),
            .test(target: featureTestsReference, skipped: skipFeatureTestsInWorkspaceScheme),
        ]
        if includeHostlessTargetWithoutScheme {
            workspaceTestTargets.append(.test(target: orphanTestsReference))
        }
        workspaceScheme = Scheme.test(
            name: "Sample-Workspace",
            testAction: .test(targets: workspaceTestTargets)
        )
        let appProject = Project.test(
            path: appProjectPath,
            targets: [app, appTests, appSnapshotTests],
            schemes: [appTestsScheme, appSnapshotTestsScheme, appAggregateScheme, allModulesScheme]
        )
        let featureProject = Project.test(
            path: featureProjectPath,
            targets: [feature, featureTests],
            schemes: [featureScheme]
        )
        let orphanProject = Project.test(
            path: orphanProjectPath,
            targets: [orphan, orphanTests]
        )
        let workspace = Workspace.test(
            name: "Sample",
            projects: [appProjectPath, featureProjectPath, orphanProjectPath],
            schemes: [workspaceScheme]
        )
        graph = Graph.test(
            workspace: workspace,
            projects: [
                appProjectPath: appProject,
                featureProjectPath: featureProject,
                orphanProjectPath: orphanProject,
            ],
            dependencies: [
                .target(name: appTests.name, path: appProjectPath): [
                    .target(name: app.name, path: appProjectPath),
                ],
                .target(name: appSnapshotTests.name, path: appProjectPath): [
                    .target(name: app.name, path: appProjectPath),
                ],
                .target(name: featureTests.name, path: featureProjectPath): [
                    .target(name: feature.name, path: featureProjectPath),
                ],
                .target(name: orphanTests.name, path: orphanProjectPath): [
                    .target(name: orphan.name, path: orphanProjectPath),
                ],
            ]
        )
        var mapperEnvironment = MapperEnvironment()
        mapperEnvironment.initialGraph = graph
        mapperEnvironment.targetTestHashes = [
            appProjectPath: [
                "AppSnapshotTests": "app-snapshot-tests-hash",
                "AppTests": "app-tests-hash",
            ],
            featureProjectPath: ["FeatureTests": "feature-tests-hash"],
            orphanProjectPath: ["OrphanTests": "orphan-tests-hash"],
        ]
        self.mapperEnvironment = mapperEnvironment
        testableSchemes = [
            allModulesScheme,
            appAggregateScheme,
            appSnapshotTestsScheme,
            appTestsScheme,
            featureSchemeWithAppBuildContext,
            featureScheme,
            workspaceScheme,
        ]
    }
}

@Suite(.coverageAttribution)
struct TestServiceBinaryCacheCoverageTests {
    /// `tuist test` reads the variant resolved from `TUIST_COVERAGE_ENABLED` and `Tuist.swift`, never from the run's
    /// `-enableCodeCoverage`, which only decides whether the run collects coverage.
    @Test(
        .inTemporaryDirectory,
        .withMockedDependencies(),
        .withMockedEnvironment(),
        arguments: [
            // TUIST_COVERAGE_ENABLED, Tuist.swift, expected
            (String?.none, false, BinaryCacheCoverage.off),
            (nil, true, .on),
            ("1", false, .on),
            ("0", true, .off),
        ]
    )
    func run_readsTheResolvedVariant(
        variable: String?,
        option: Bool,
        expected: BinaryCacheCoverage
    ) async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let environment = try #require(Environment.mocked)
        environment.variables["TUIST_COVERAGE_ENABLED"] = variable
        let fixture = TestServiceSchemePlanningFixture(
            scenario: SchemePlanningScenario(rootDirectory: temporaryDirectory),
            config: .test(project: .generated(.test(generationOptions: .test(coverage: .init(enabled: option)))))
        )

        try await fixture.run(
            path: temporaryDirectory,
            passthroughXcodeBuildArguments: ["-enableCodeCoverage", "YES"]
        )

        verify(fixture.generatorFactory)
            .testing(
                config: .any, testPlan: .any, includedTargets: .any, excludedTargets: .any, skipUITests: .any,
                skipUnitTests: .any, configuration: .any, ignoreBinaryCache: .any, ignoreSelectiveTesting: .any,
                cacheStorage: .any, destination: .any, schemeName: .any,
                coverage: .value(expected),
                sdkSelection: .any
            )
            .called(1)
    }
}

@Suite(.coverageAttribution)
struct TestServiceCacheDestinationTests {
    @Test(
        .inTemporaryDirectory,
        .withMockedDependencies(),
        arguments: [
            (CacheDestination.all, [String](), BinaryCacheSDKSelection.all),
            (.simulator, [], .simulators),
            (.simulator, ["-destination", "platform=iOS Simulator,name=iPhone 17"], .simulators),
            (.device, ["-destination", "platform=iOS,id=00008110-000A"], .devices),
            (.device, ["-destination", "generic/platform=iOS"], .devices),
        ]
    )
    func run_generatesWithTheSelectedDestination(
        destination: CacheDestination,
        passthroughXcodeBuildArguments: [String],
        expected: BinaryCacheSDKSelection
    ) async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fixture = TestServiceSchemePlanningFixture(
            scenario: SchemePlanningScenario(rootDirectory: temporaryDirectory)
        )

        try await fixture.run(
            path: temporaryDirectory,
            passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
            cacheDestination: destination
        )

        verify(fixture.generatorFactory)
            .testing(
                config: .any, testPlan: .any, includedTargets: .any, excludedTargets: .any, skipUITests: .any,
                skipUnitTests: .any, configuration: .any, ignoreBinaryCache: .any, ignoreSelectiveTesting: .any,
                cacheStorage: .any, destination: .any, schemeName: .any, coverage: .any,
                sdkSelection: .value(expected)
            )
            .called(1)
    }

    @Test(arguments: [
        (
            CacheDestination.simulator,
            ["-destination", "platform=iOS,id=00008110-000A"],
            "-destination 'platform=iOS,id=00008110-000A'"
        ),
        (.simulator, ["-destination", "generic/platform=iOS"], "-destination 'generic/platform=iOS'"),
        (
            .simulator,
            ["-destination", "platform=macOS,variant=Mac Catalyst"],
            "-destination 'platform=macOS,variant=Mac Catalyst'"
        ),
        (
            .device,
            ["-destination", "platform=iOS Simulator,name=iPhone 17"],
            "-destination 'platform=iOS Simulator,name=iPhone 17'"
        ),
        (
            .device,
            ["-destination", "platform=iOS,id=00008110-000A", "-destination", "generic/platform=iOS Simulator"],
            "-destination 'generic/platform=iOS Simulator'"
        ),
    ])
    func validate_rejectsConflictingXcodebuildDestinations(
        destination: CacheDestination,
        passthroughXcodeBuildArguments: [String],
        argument: String
    ) {
        #expect(throws: TestServiceError.cacheDestinationConflict(destination: destination, argument: argument)) {
            try TestService.validate(
                cacheDestination: destination,
                deviceName: nil,
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
            )
        }
    }

    @Test func validate_rejectsASimulatorDeviceNameForDevices() {
        #expect(throws: TestServiceError.cacheDestinationConflict(destination: .device, argument: "--device iPhone 17")) {
            try TestService.validate(
                cacheDestination: .device,
                deviceName: "iPhone 17",
                passthroughXcodeBuildArguments: ["-destination", "platform=iOS,id=00008110-000A"]
            )
        }
    }

    @Test func validate_requiresAnXcodebuildDestinationForDevices() {
        #expect(throws: TestServiceError.deviceCacheDestinationRequiresXcodebuildDestination) {
            try TestService.validate(cacheDestination: .device, deviceName: nil, passthroughXcodeBuildArguments: [])
        }
    }

    @Test(arguments: [
        (CacheDestination.simulator, ["-destination", "platform=macOS"]),
        (.device, ["-destination", "platform=macOS,arch=arm64"]),
        (.simulator, ["-destination", "id=6F3A2B10"]),
        (.all, ["-destination", "platform=macOS,variant=Mac Catalyst"]),
        (.simulator, []),
    ])
    func validate_acceptsCompatibleXcodebuildDestinations(
        destination: CacheDestination,
        passthroughXcodeBuildArguments: [String]
    ) throws {
        try TestService.validate(
            cacheDestination: destination,
            deviceName: nil,
            passthroughXcodeBuildArguments: passthroughXcodeBuildArguments
        )
    }
}

struct TestHashStorageCase: Sendable, CustomTestStringConvertible {
    var testTargets: [String] = []
    var passthroughXcodeBuildArguments: [String] = []
    let storedTargetNames: [String]

    var testDescription: String {
        "test targets \(testTargets), passthrough \(passthroughXcodeBuildArguments)"
    }
}

private struct CapturedTestRun: Equatable {
    let scheme: String
    let action: XcodeBuildTestAction
    let testTargets: [TestIdentifier]
    let resultBundlePath: AbsolutePath?
    let derivedDataPath: AbsolutePath?
}

private final class TestRunCapture {
    var runs: [CapturedTestRun] = []
}

private struct TestServiceSchemePlanningFixture {
    let cacheStorage = MockCacheStoring()
    let generatorFactory = MockGeneratorFactorying()

    private let capture: TestRunCapture
    private let runMetadataStorage = RunMetadataStorage()
    private let subject: TestService

    var testRuns: [CapturedTestRun] {
        capture.runs
    }

    init(scenario: SchemePlanningScenario, config: Tuist = .test(project: .testGeneratedProject())) {
        let capture = TestRunCapture()
        self.capture = capture
        let generator = MockGenerating()
        let cacheStorageFactory = MockCacheStorageFactorying()
        let xcodebuildController = MockXcodeBuildControlling()
        let buildGraphInspector = MockBuildGraphInspecting()
        let simulatorController = MockSimulatorControlling()
        let cacheDirectoriesProvider = MockCacheDirectoriesProviding()
        let configLoader = MockConfigLoading()
        let xcodeBuildArgumentParser = MockXcodeBuildArgumentParsing()
        let derivedDataLocator = MockDerivedDataLocating()

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(config)
        given(cacheStorageFactory)
            .cacheStorage(config: .any)
            .willReturn(cacheStorage)
        given(cacheStorage)
            .store(.any, cacheCategory: .any)
            .willReturn([])
        given(cacheDirectoriesProvider)
            .cacheDirectory(for: .value(.runs))
            .willReturn(scenario.rootDirectory)
        given(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .willReturn(generator)
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in
                (path, scenario.graph, scenario.mapperEnvironment)
            }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(scenario.testableSchemes)
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn([scenario.workspaceScheme])
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(.test())
        given(buildGraphInspector)
            .buildArguments(project: .any, target: .any, configuration: .any, skipSigning: .any)
            .willReturn([])
        given(simulatorController)
            .findAvailableDevice(
                platform: .any,
                version: .any,
                minVersion: .any,
                deviceName: .any
            )
            .willReturn(.test())
        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(.test(derivedDataPath: nil, destination: nil))
        given(derivedDataLocator)
            .locate(for: .any)
            .willReturn(scenario.rootDirectory.appending(component: "DerivedData"))
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willProduce { _, scheme, _, _, action, _, derivedDataPath, resultBundlePath, _, _, testTargets, _, _, _ in
                capture.runs.append(
                    CapturedTestRun(
                        scheme: scheme,
                        action: action,
                        testTargets: testTargets,
                        resultBundlePath: resultBundlePath,
                        derivedDataPath: derivedDataPath
                    )
                )
            }

        subject = TestService(
            generatorFactory: generatorFactory,
            cacheStorageFactory: cacheStorageFactory,
            xcodebuildController: xcodebuildController,
            buildGraphInspector: buildGraphInspector,
            simulatorController: simulatorController,
            cacheDirectoriesProvider: cacheDirectoriesProvider,
            configLoader: configLoader,
            xcodeBuildArgumentParser: xcodeBuildArgumentParser,
            derivedDataLocator: derivedDataLocator
        )
    }

    func run(
        path: AbsolutePath,
        action: XcodeBuildTestAction = .test,
        platform: String? = nil,
        resultBundlePath: AbsolutePath? = nil,
        derivedDataPath: AbsolutePath? = nil,
        testTargets: [TestIdentifier] = [],
        passthroughXcodeBuildArguments: [String] = [],
        cacheDestination: CacheDestination = .all
    ) async throws {
        try await RunMetadataStorage.$current.withValue(runMetadataStorage) {
            try await subject.run(
                runId: "run-id",
                schemeName: nil,
                clean: false,
                noUpload: false,
                configuration: nil,
                path: path,
                deviceName: nil,
                platform: platform,
                osVersion: nil,
                action: action,
                rosetta: false,
                skipUITests: false,
                skipUnitTests: false,
                resultBundlePath: resultBundlePath,
                derivedDataPath: derivedDataPath?.pathString,
                retryCount: 0,
                testTargets: testTargets,
                skipTestTargets: [],
                testPlanConfiguration: nil,
                ignoreBinaryCache: false,
                ignoreSelectiveTesting: false,
                generateOnly: false,
                passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
                mode: .local,
                cacheDestination: cacheDestination
            )
        }
    }
}

extension [String] {
    fileprivate func containsConsecutive(_ first: String, _ second: String) -> Bool {
        for index in indices.dropLast() where self[index] == first && self[index + 1] == second {
            return true
        }
        return false
    }
}

@Suite(.coverageAttribution)
struct TestServiceStressNewTestsTests {
    @Test(.inTemporaryDirectory, .withMockedDependencies(), arguments: [StressNewTestsMode.report, .enforce])
    func run_withholds_the_hash_of_a_target_with_a_flaky_new_test(mode: StressNewTestsMode) async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "Project")
        let scheme = Scheme.test(
            name: "UnitTests",
            testAction: .test(targets: [
                .test(target: TargetReference(projectPath: projectPath, name: "FlakyTests")),
                .test(target: TargetReference(projectPath: projectPath, name: "StableTests")),
            ])
        )
        let fixture = TestServiceStressNewTestsFixture(
            rootDirectory: temporaryDirectory,
            projectPath: projectPath,
            testTargetNames: ["FlakyTests", "StableTests"],
            schemes: [scheme],
            stressResults: [try .flaky(mode: mode, target: "FlakyTests")]
        )

        try await fixture.run(path: temporaryDirectory, stressNewTests: mode, expectingBlock: mode == .enforce)

        #expect(fixture.storedTestHashes == (mode == .enforce ? [] : [["StableTests"]]))
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies(), arguments: [StressNewTestsMode.report, .enforce])
    func run_withholds_the_hash_of_a_target_an_earlier_scheme_ran_when_a_later_scheme_finds_a_flaky_new_test(
        mode: StressNewTestsMode
    ) async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "Project")
        let sharedTests = TargetReference(projectPath: projectPath, name: "SharedTests")
        let firstScheme = Scheme.test(
            name: "First",
            testAction: .test(targets: [
                .test(target: sharedTests),
                .test(target: TargetReference(projectPath: projectPath, name: "FirstTests")),
            ])
        )
        let secondScheme = Scheme.test(
            name: "Second",
            testAction: .test(targets: [
                .test(target: sharedTests),
                .test(target: TargetReference(projectPath: projectPath, name: "SecondTests")),
            ])
        )
        let fixture = TestServiceStressNewTestsFixture(
            rootDirectory: temporaryDirectory,
            projectPath: projectPath,
            testTargetNames: ["FirstTests", "SecondTests", "SharedTests"],
            schemes: [firstScheme, secondScheme],
            stressResults: [.passed(mode: mode), try .flaky(mode: mode, target: "SharedTests")]
        )

        try await fixture.run(path: temporaryDirectory, stressNewTests: mode, expectingBlock: mode == .enforce)

        #expect(fixture.storedTestHashes == [mode == .enforce ? ["FirstTests"] : ["FirstTests", "SecondTests"]])
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies(), arguments: [StressNewTestsMode.report, .enforce])
    func run_without_building_withholds_the_hash_of_a_target_with_a_flaky_new_test(
        mode: StressNewTestsMode
    ) async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let testProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await FileSystem().makeDirectory(at: testProductsPath)
        try await FileSystem().writeAsJSON(
            SelectiveTestingGraph(testTargetHashes: ["FlakyTests": "FlakyTests-hash", "StableTests": "StableTests-hash"]),
            at: testProductsPath.appending(component: SelectiveTestingGraph.fileName)
        )
        let fixture = TestServiceStressNewTestsFixture(
            rootDirectory: temporaryDirectory,
            projectPath: temporaryDirectory.appending(component: "Project"),
            testTargetNames: ["FlakyTests", "StableTests"],
            schemes: [],
            stressResults: [try .flaky(mode: mode, target: "FlakyTests")]
        )

        try await fixture.run(
            path: temporaryDirectory,
            action: .testWithoutBuilding,
            stressNewTests: mode,
            expectingBlock: mode == .enforce,
            passthroughXcodeBuildArguments: ["-testProductsPath", testProductsPath.pathString]
        )

        #expect(fixture.storedTestHashes == [["StableTests"]])
    }
}

private final class StressNewTestsFixtureState {
    var stressResults: [StressNewTestsResult?]
    var storedTestHashes: [Set<String>] = []

    init(stressResults: [StressNewTestsResult?]) {
        self.stressResults = stressResults
    }
}

private struct TestServiceStressNewTestsFixture {
    private let state: StressNewTestsFixtureState
    private let runMetadataStorage = RunMetadataStorage()
    private let subject: TestService

    /// The target names in each selective-testing hash upload.
    var storedTestHashes: [Set<String>] {
        state.storedTestHashes
    }

    init(
        rootDirectory: AbsolutePath,
        projectPath: AbsolutePath,
        testTargetNames: [String],
        schemes: [Scheme],
        stressResults: [StressNewTestsResult?]
    ) {
        let state = StressNewTestsFixtureState(stressResults: stressResults)
        self.state = state
        let generator = MockGenerating()
        let generatorFactory = MockGeneratorFactorying()
        let cacheStorage = MockCacheStoring()
        let cacheStorageFactory = MockCacheStorageFactorying()
        let xcodebuildController = MockXcodeBuildControlling()
        let buildGraphInspector = MockBuildGraphInspecting()
        let simulatorController = MockSimulatorControlling()
        let cacheDirectoriesProvider = MockCacheDirectoriesProviding()
        let configLoader = MockConfigLoading()
        let xcResultService = MockXCResultServicing()
        let xcodeBuildArgumentParser = MockXcodeBuildArgumentParsing()
        let gitController = MockGitControlling()
        let derivedDataLocator = MockDerivedDataLocating()
        let serverEnvironmentService = MockServerEnvironmentServicing()
        let stressNewTestsService = MockStressNewTestsServicing()

        let graph = Graph.test(
            projects: [
                projectPath: .test(
                    path: projectPath,
                    targets: testTargetNames.map { Target.test(name: $0, product: .unitTests) },
                    schemes: schemes
                ),
            ]
        )
        var mapperEnvironment = MapperEnvironment()
        mapperEnvironment.initialGraph = graph
        mapperEnvironment.targetTestHashes = [
            projectPath: Dictionary(uniqueKeysWithValues: testTargetNames.map { ($0, "\($0)-hash") }),
        ]

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "tuist/tuist"))
        given(cacheStorageFactory)
            .cacheStorage(config: .any)
            .willReturn(cacheStorage)
        given(cacheStorageFactory)
            .cacheLocalStorage()
            .willReturn(cacheStorage)
        given(cacheStorage)
            .store(.any, cacheCategory: .any)
            .willProduce { items, cacheCategory in
                if cacheCategory == .selectiveTests {
                    state.storedTestHashes.append(Set(items.keys.map(\.name)))
                }
                return []
            }
        given(cacheDirectoriesProvider)
            .cacheDirectory(for: .value(.runs))
            .willReturn(rootDirectory)
        given(generatorFactory)
            .testing(
                config: .any,
                testPlan: .any,
                includedTargets: .any,
                excludedTargets: .any,
                skipUITests: .any,
                skipUnitTests: .any,
                configuration: .any,
                ignoreBinaryCache: .any,
                ignoreSelectiveTesting: .any,
                cacheStorage: .any,
                destination: .any,
                schemeName: .any,
                coverage: .any,
                sdkSelection: .any
            )
            .willReturn(generator)
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willProduce { path, _ in (path, graph, mapperEnvironment) }
        given(buildGraphInspector)
            .testableSchemes(graphTraverser: .any)
            .willReturn(schemes)
        given(buildGraphInspector)
            .workspaceSchemes(graphTraverser: .any)
            .willReturn(schemes)
        given(buildGraphInspector)
            .testableTarget(
                scheme: .any,
                testPlan: .any,
                testTargets: .any,
                skipTestTargets: .any,
                graphTraverser: .any,
                action: .any
            )
            .willReturn(.test())
        given(buildGraphInspector)
            .buildArguments(project: .any, target: .any, configuration: .any, skipSigning: .any)
            .willReturn([])
        given(simulatorController)
            .findAvailableDevice(platform: .any, version: .any, minVersion: .any, deviceName: .any)
            .willReturn(.test())
        given(xcodeBuildArgumentParser)
            .parse(.any)
            .willReturn(.test(derivedDataPath: nil, destination: nil))
        given(derivedDataLocator)
            .locate(for: .any)
            .willReturn(rootDirectory.appending(component: "DerivedData"))
        given(gitController)
            .isInGitRepository(workingDirectory: .any)
            .willReturn(true)
        given(gitController)
            .topLevelGitDirectory(workingDirectory: .any)
            .willReturn(rootDirectory)
        given(gitController)
            .gitInfo(workingDirectory: .any)
            .willReturn(.test())
        given(serverEnvironmentService)
            .url(configServerURL: .any)
            .willReturn(URL(string: "https://tuist.dev")!)
        given(xcodebuildController)
            .test(
                .any,
                scheme: .any,
                clean: .any,
                destination: .any,
                action: .any,
                rosetta: .any,
                derivedDataPath: .any,
                resultBundlePath: .any,
                arguments: .any,
                retryCount: .any,
                testTargets: .any,
                skipTestTargets: .any,
                testPlanConfiguration: .any,
                passthroughXcodeBuildArguments: .any
            )
            .willReturn()
        given(xcodebuildController)
            .run(arguments: .any)
            .willReturn()
        given(xcResultService)
            .parse(path: .any, rootDirectory: .any)
            .willReturn(
                TestSummary(
                    testPlanName: nil,
                    status: .passed,
                    duration: nil,
                    testModules: testTargetNames.map { module in
                        TestModule(
                            name: module,
                            status: .passed,
                            duration: 0,
                            testSuites: [],
                            testCases: [
                                TestCase(
                                    name: "testNew",
                                    testSuite: nil,
                                    module: module,
                                    duration: nil,
                                    status: .passed,
                                    failures: []
                                ),
                            ]
                        )
                    }
                )
            )
        given(xcResultService)
            .parseTestStatuses(path: .any)
            .willReturn(TestResultStatuses(testCases: []))
        given(xcResultService)
            .coveredFilePaths(path: .any)
            .willReturn(nil)
        given(stressNewTestsService)
            .run(
                mode: .any,
                testSummary: .any,
                firstPassFailed: .any,
                fullHandle: .any,
                serverURL: .any,
                coverage: .any,
                mutedTests: .any,
                resultBundleDirectory: .any,
                stressPass: .any
            )
            .willProduce { _, _, _, _, _, _, _, _, _ in
                state.stressResults.isEmpty ? nil : state.stressResults.removeFirst()
            }

        subject = TestService(
            generatorFactory: generatorFactory,
            cacheStorageFactory: cacheStorageFactory,
            xcodebuildController: xcodebuildController,
            buildGraphInspector: buildGraphInspector,
            simulatorController: simulatorController,
            cacheDirectoriesProvider: cacheDirectoriesProvider,
            configLoader: configLoader,
            xcResultService: xcResultService,
            xcodeBuildArgumentParser: xcodeBuildArgumentParser,
            gitController: gitController,
            derivedDataLocator: derivedDataLocator,
            serverEnvironmentService: serverEnvironmentService,
            uploadBuildRunService: nil,
            stressNewTestsService: stressNewTestsService
        )
    }

    func run(
        path: AbsolutePath,
        action: XcodeBuildTestAction = .test,
        stressNewTests: StressNewTestsMode,
        expectingBlock: Bool,
        passthroughXcodeBuildArguments: [String] = []
    ) async throws {
        let run = {
            try await RunMetadataStorage.$current.withValue(runMetadataStorage) {
                try await AlertController.$current.withValue(AlertController()) {
                    try await subject.run(
                        runId: "run-id",
                        schemeName: nil,
                        clean: false,
                        noUpload: false,
                        configuration: nil,
                        path: path,
                        deviceName: nil,
                        platform: nil,
                        osVersion: nil,
                        action: action,
                        rosetta: false,
                        skipUITests: false,
                        skipUnitTests: false,
                        resultBundlePath: nil,
                        derivedDataPath: nil,
                        retryCount: 0,
                        testTargets: [],
                        skipTestTargets: [],
                        testPlanConfiguration: nil,
                        ignoreBinaryCache: false,
                        ignoreSelectiveTesting: false,
                        generateOnly: false,
                        passthroughXcodeBuildArguments: passthroughXcodeBuildArguments,
                        skipQuarantine: true,
                        mode: .off,
                        stressNewTests: stressNewTests
                    )
                }
            }
        }
        if expectingBlock {
            await #expect(throws: StressNewTestsError.self) { try await run() }
        } else {
            try await run()
        }
    }
}

extension StressNewTestsResult {
    fileprivate static func passed(mode: StressNewTestsMode) -> StressNewTestsResult {
        StressNewTestsResult(
            mode: mode,
            outcome: .noCandidates,
            newCount: 0,
            stressedCount: 0,
            excludedCount: 0,
            knownCount: 10,
            candidates: []
        )
    }

    fileprivate static func flaky(mode: StressNewTestsMode, target: String) throws -> StressNewTestsResult {
        StressNewTestsResult(
            mode: mode,
            outcome: .disagreed,
            newCount: 1,
            stressedCount: 1,
            excludedCount: 0,
            knownCount: 10,
            candidates: [
                StressNewTestsCandidate(
                    identifier: try TestIdentifier(target: target, class: "\(target)Case", method: "testNew"),
                    repetitions: 10,
                    failedRepetitions: 3,
                    outcome: .disagreed,
                    isQuarantined: false
                ),
            ]
        )
    }
}

@Suite(.coverageAttribution)
struct TestServiceCoverageEnabledTests {
    /// A run coverage-based selection left nothing to run measured nothing on purpose: its empty
    /// partial block lets the server fold the commit with the skipped tests carried. Without
    /// coverage, or without a selection, it sends none.
    @Test func reportsEmptyPartialCoverageOnlyForASelectionThatRanNothing() {
        #expect(
            TestService.skippedRunCoverage(coverageEnabled: true, testImpactRunId: "run")
                == TestRunCoverage(tool: "xccov", partial: true, files: [])
        )
        #expect(TestService.skippedRunCoverage(coverageEnabled: true, testImpactRunId: nil) == nil)
        #expect(TestService.skippedRunCoverage(coverageEnabled: false, testImpactRunId: "run") == nil)
        #expect(TestService.skippedRunCoverage(coverageEnabled: nil, testImpactRunId: "run") == nil)
    }

    @Test(.withMockedEnvironment())
    func isFalseWhenTuistDoesNotUploadCoverage() {
        #expect(
            TestService.coverageEnabled(
                testAction: .test(coverage: true),
                xcodebuildArguments: ["-enableCodeCoverage", "YES"],
                config: .test(fullHandle: "tuist/tuist")
            ) == false
        )
    }

    @Test(.withMockedEnvironment())
    func prefersThePassthroughFlagOverTheScheme() {
        Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = "1"
        let config = TuistConfig.Tuist.test(fullHandle: "tuist/tuist")

        #expect(
            TestService.coverageEnabled(
                testAction: .test(coverage: false),
                xcodebuildArguments: ["-enableCodeCoverage", "YES"],
                config: config
            ) == true
        )
        #expect(
            TestService.coverageEnabled(
                testAction: .test(coverage: true),
                xcodebuildArguments: ["-enableCodeCoverage", "NO"],
                config: config
            ) == false
        )
    }

    @Test(.withMockedEnvironment())
    func readsTheSchemeAndLeavesTestPlansUnknown() throws {
        Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = "1"
        let config = TuistConfig.Tuist.test(fullHandle: "tuist/tuist")
        let plan = TestPlan(
            path: try AbsolutePath(validating: "/Project/App.xctestplan"),
            testTargets: [],
            isDefault: true
        )

        #expect(TestService.coverageEnabled(testAction: .test(coverage: true), xcodebuildArguments: [], config: config) == true)
        #expect(TestService.coverageEnabled(testAction: .test(coverage: false), xcodebuildArguments: [], config: config) == false)
        #expect(
            TestService.coverageEnabled(
                testAction: .test(coverage: true, testPlans: [plan]),
                xcodebuildArguments: [],
                config: config
            ) == nil
        )
        #expect(TestService.coverageEnabled(testAction: nil, xcodebuildArguments: [], config: config) == nil)
    }

    @Test func findsTheTestedScheme() {
        let graph = Graph.test(workspace: .test(name: "App", schemes: [.test(name: "App-Workspace"), .test(name: "Custom")]))

        #expect(TestService.testedScheme(named: "Custom", in: graph)?.name == "Custom")
        #expect(TestService.testedScheme(named: nil, in: graph)?.name == "App-Workspace")
        #expect(TestService.testedScheme(named: "Missing", in: graph) == nil)
    }

    @Test func listsTheRepositoryTargetsThatCameFromTheCacheAsPlainBinaries() throws {
        let repositoryPath = try AbsolutePath(validating: "/repo")
        let packagePath = try AbsolutePath(validating: "/repo/.build/checkouts/Package")
        let graph = Graph.test(projects: [
            repositoryPath: .test(path: repositoryPath),
            packagePath: .test(path: packagePath, type: .external(hash: "revision")),
        ])
        let items: [AbsolutePath: [String: CacheItem]] = [
            repositoryPath: [
                "Plain": .test(name: "Plain", source: .remote, cacheCategory: .binaries, instrumented: false),
                "Instrumented": .test(name: "Instrumented", source: .remote, cacheCategory: .binaries, instrumented: true),
                "Unknown": .test(name: "Unknown", source: .miss, cacheCategory: .binaries),
            ],
            packagePath: [
                "Package": .test(name: "Package", source: .remote, cacheCategory: .binaries, instrumented: false),
            ],
        ]

        #expect(TestService.plainRepositoryBinaries(items, graph: graph) == ["Plain"])
    }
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

@Suite(.coverageAttribution)
struct TestServiceTargetQueryTests {
    private enum Failure: Error {
        case unexpectedTestExecution
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies(), arguments: [
        "tag:snapshot", "AppTests/Suite/testView",
    ], [false, true])
    func disjointShardSkipsSuccessfully(query: String, callerOwnedProducts: Bool) async throws {
        let shard = try await makeShard(identifiers: ["OtherTests/Suite"])
        let (subject, _) = makeSubject(shard: shard)

        try await run(subject, productsPath: shard.testProductsPath, included: [query], callerOwnedProducts: callerOwnedProducts)

        #expect(try await FileSystem().exists(shard.testProductsPath) == callerOwnedProducts)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies(), arguments: [
        (["tag:missing"], [], false),
        (["tag:snapshot"], [], true),
        ([], ["tag:snapshot"], true),
    ], [false, true])
    func invalidFiltersRespectProductsOwnership(
        selection: (included: [String], excluded: [String], legacy: Bool),
        callerOwnedProducts: Bool
    ) async throws {
        let shard = try await makeShard(identifiers: ["AppTests/Suite"], legacy: selection.legacy)
        let (subject, _) = makeSubject(shard: shard)

        if selection.legacy {
            await #expect(throws: TestIdentifier.Error.self) {
                try await run(
                    subject,
                    productsPath: shard.testProductsPath,
                    included: selection.included,
                    excluded: selection.excluded,
                    callerOwnedProducts: callerOwnedProducts
                )
            }
        } else {
            await #expect(throws: FocusTargetsGraphMappersError.noTargetsFound) {
                try await run(
                    subject,
                    productsPath: shard.testProductsPath,
                    included: selection.included,
                    excluded: selection.excluded,
                    callerOwnedProducts: callerOwnedProducts
                )
            }
        }

        #expect(try await FileSystem().exists(shard.testProductsPath) == callerOwnedProducts)
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies(), arguments: [
        ([], ["AppTests/Suite", "OtherTests"], ["AppTests/Suite", "OtherTests"]),
        (["tag:snapshot"], ["AppTests/Suite", "OtherTests"], ["AppTests/Suite"]),
        (["AppTests/Suite/testView"], ["AppTests/Suite", "OtherTests"], ["AppTests/Suite/testView"]),
        (["tag:snapshot"], [], ["AppTests"]),
    ])
    func shardSelectionDoesNotWiden(
        selection: (included: [String], assigned: [String], expected: [String])
    ) async throws {
        let shard = try await makeShard(identifiers: selection.assigned)
        let (subject, command) = makeSubject(shard: shard)
        command.reset()
        given(command).run(arguments: .any).willReturn()

        try await run(subject, productsPath: shard.testProductsPath, included: selection.included)

        verify(command).run(arguments: .matching { arguments in
            let identifiers = arguments.indices.filter { arguments[$0] == "-only-testing" }.map { arguments[$0 + 1] }
            return identifiers == selection.expected
                && arguments.containsConsecutive("-skip-testing", "AppTests/SkippedSuite")
        }).called(1)
        #expect(try await !FileSystem().exists(shard.testProductsPath))
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies(), .withMockedLogger(), arguments: [
        XcodeBuildTestAction.test, .build,
    ])
    func generatedProjectResolvesTagsBeforeFilteringCachedTargets(action: XcodeBuildTestAction) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let products = directory.appending(component: "Tests.xctestproducts")
        try await FileSystem().makeDirectory(at: products)
        let app = Target.test(
            name: "AppTests", product: .unitTests, bundleId: "io.tuist.AppTests", metadata: .metadata(tags: ["snapshot"])
        )
        let cached = Target.test(
            name: "CachedTests", product: .unitTests, bundleId: "io.tuist.CachedTests", metadata: .metadata(tags: ["snapshot"])
        )
        let scheme = Scheme.test(name: "Tests", testAction: .test(targets: [
            .test(target: .init(projectPath: directory, name: app.name)),
        ]))
        let graph = Graph.test(
            workspace: .test(schemes: [scheme]),
            projects: [directory: .test(path: directory, targets: [app])]
        )
        var environment = MapperEnvironment()
        environment.initialGraph = .test(
            workspace: .test(schemes: [.test(name: "Tests", testAction: .test(targets: [
                .test(target: .init(projectPath: directory, name: app.name)),
                .test(target: .init(projectPath: directory, name: cached.name)),
            ]))]),
            projects: [directory: .test(path: directory, targets: [app, cached])]
        )
        let generator = MockGenerating()
        given(generator).generateWithGraph(path: .any, options: .any).willReturn((directory, graph, environment))
        let factory = MockGeneratorFactorying()
        given(factory).testing(
            config: .any,
            testPlan: .any,
            includedTargets: .any,
            excludedTargets: .any,
            skipUITests: .any,
            skipUnitTests: .any,
            configuration: .any,
            ignoreBinaryCache: .any,
            ignoreSelectiveTesting: .any,
            cacheStorage: .any,
            destination: .any,
            schemeName: .any,
            coverage: .any,
            sdkSelection: .any
        ).willReturn(generator)
        let inspector = MockBuildGraphInspecting()
        given(inspector).testableSchemes(graphTraverser: .any).willReturn([])
        given(inspector).workspaceSchemes(graphTraverser: .any).willReturn([scheme])
        given(inspector).testableTarget(
            scheme: .any, testPlan: .any, testTargets: .any, skipTestTargets: .any, graphTraverser: .any, action: .any
        ).willReturn(.test(target: app))
        given(inspector).buildArguments(project: .any, target: .any, configuration: .any, skipSigning: .any).willReturn([])
        let config = MockConfigLoading()
        given(config).loadConfig(path: .any).willReturn(.test(project: .testGeneratedProject()))
        let cache = MockCacheStoring()
        given(cache).store(.any, cacheCategory: .any).willReturn([])
        let caches = MockCacheStorageFactorying()
        given(caches).cacheStorage(config: .any).willReturn(cache)
        let directories = MockCacheDirectoriesProviding()
        given(directories).cacheDirectory(for: .any).willReturn(directory)
        let derivedData = MockDerivedDataLocating()
        given(derivedData).locate(for: .any).willReturn(directory.appending(component: "DerivedData"))
        let command = MockXcodeBuildControlling()
        given(command).test(
            .any, scheme: .any, clean: .any, destination: .any, action: .any, rosetta: .any,
            derivedDataPath: .any, resultBundlePath: .any, arguments: .any, retryCount: .any,
            testTargets: .any, skipTestTargets: .any, testPlanConfiguration: .any, passthroughXcodeBuildArguments: .any
        ).willReturn()
        let subject = TestService(
            generatorFactory: factory,
            cacheStorageFactory: caches,
            xcodebuildController: command,
            buildGraphInspector: inspector,
            cacheDirectoriesProvider: directories,
            configLoader: config,
            derivedDataLocator: derivedData
        )

        try await run(
            subject,
            productsPath: products,
            included: ["tag:snapshot"],
            excluded: ["tag:snapshot/SkippedSuite"],
            callerOwnedProducts: true,
            action: action,
            shardIndex: nil
        )

        verify(command).test(
            .any, scheme: .value("Tests"), clean: .any, destination: .any, action: .value(action), rosetta: .any,
            derivedDataPath: .any, resultBundlePath: .any, arguments: .any, retryCount: .any,
            testTargets: .value([try TestIdentifier(string: "AppTests")]),
            skipTestTargets: .value([
                try TestIdentifier(string: "AppTests/SkippedSuite"), try TestIdentifier(string: "CachedTests/SkippedSuite"),
            ]),
            testPlanConfiguration: .any, passthroughXcodeBuildArguments: .any
        ).called(1)
        #expect(Logger.testingLogHandler.collected[.notice, ==].contains(
            "The following targets have not changed since the last successful run and will be skipped: CachedTests"
        ))
        if action == .build {
            let metadata: SelectiveTestingGraph = try await FileSystem().readJSONFile(
                at: products.appending(component: SelectiveTestingGraph.fileName)
            )
            #expect(metadata.testTargetTags == ["AppTests": ["snapshot"], "CachedTests": ["snapshot"]])
            #expect(metadata.requestedTestIdentifiers == ["AppTests", "CachedTests"])
            #expect(metadata.builtTestTargetNames == ["AppTests"])
        }
    }

    private func makeShard(identifiers: [String], legacy: Bool = false) async throws -> Shard {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let products = directory.appending(component: "Tests.xctestproducts")
        try await FileSystem().makeDirectory(at: products)
        return Shard(
            reference: "ref",
            shardPlanId: "plan",
            testProductsPath: products,
            testIdentifiers: identifiers,
            skipTestIdentifiers: ["AppTests/SkippedSuite"],
            modules: ["AppTests", "OtherTests"],
            selectiveTestingGraph: SelectiveTestingGraph(
                testTargetHashes: [:],
                testTargetTags: legacy ? nil : ["AppTests": ["snapshot"], "OtherTests": []]
            )
        )
    }

    private func makeSubject(shard: Shard) -> (TestService, MockXcodeBuildControlling) {
        let configLoader = MockConfigLoading()
        given(configLoader).loadConfig(path: .any)
            .willReturn(.test(project: .testGeneratedProject(), fullHandle: "org/project"))
        let shards = MockShardServicing()
        given(shards).shard(
            shardIndex: .any,
            fullHandle: .any,
            serverURL: .any,
            reference: .any,
            shardPlanId: .any,
            testProductsPath: .any,
            testProductsArchivePath: .any
        ).willReturn(shard)
        let command = MockXcodeBuildControlling()
        given(command).run(arguments: .any).willThrow(Failure.unexpectedTestExecution)
        let server = MockServerEnvironmentServicing()
        given(server).url(configServerURL: .any).willReturn(URL(string: "https://tuist.dev")!)
        let directories = MockCacheDirectoriesProviding()
        given(directories).cacheDirectory(for: .any).willReturn(shard.testProductsPath.parentDirectory)
        let cache = MockCacheStorageFactorying()
        given(cache).cacheStorage(config: .any).willReturn(MockCacheStoring())
        let git = MockGitControlling()
        given(git).isInGitRepository(workingDirectory: .any).willReturn(true)
        given(git).topLevelGitDirectory(workingDirectory: .any).willReturn(shard.testProductsPath.parentDirectory)
        let results = MockXCResultServicing()
        given(results).parse(path: .any, rootDirectory: .any).willReturn(nil)
        return (
            TestService(
                cacheStorageFactory: cache,
                xcodebuildController: command,
                cacheDirectoriesProvider: directories,
                configLoader: configLoader,
                xcResultService: results,
                gitController: git,
                serverEnvironmentService: server,
                shardService: shards
            ),
            command
        )
    }

    private func run(
        _ subject: TestService,
        productsPath: AbsolutePath,
        included: [String],
        excluded: [String] = [],
        callerOwnedProducts: Bool = false,
        action: XcodeBuildTestAction = .testWithoutBuilding,
        shardIndex: Int? = 0
    ) async throws {
        var arguments = ["-destination", "platform=macOS"]
        if callerOwnedProducts {
            arguments += ["-testProductsPath", productsPath.pathString]
        }
        try await RunMetadataStorage.$current.withValue(RunMetadataStorage()) {
            try await subject.run(
                runId: "run",
                schemeName: nil,
                clean: false,
                noUpload: false,
                configuration: nil,
                path: productsPath.parentDirectory,
                deviceName: nil,
                platform: nil,
                osVersion: nil,
                action: action,
                rosetta: false,
                skipUITests: false,
                skipUnitTests: false,
                resultBundlePath: nil,
                derivedDataPath: nil,
                retryCount: 0,
                testTargets: try included.map(TestIdentifier.init(string:)),
                skipTestTargets: try excluded.map(TestIdentifier.init(string:)),
                testPlanConfiguration: nil,
                ignoreBinaryCache: true,
                ignoreSelectiveTesting: true,
                generateOnly: false,
                passthroughXcodeBuildArguments: arguments,
                skipQuarantine: true,
                shardReference: "ref",
                shardIndex: shardIndex,
                mode: .local
            )
        }
    }
}

/// Records coverage selection the way `TestImpactGraphMapper` does when hashing skipped every test
/// module, then generates through `generator`.
private struct HashSkippedTestImpactGenerator: Generating {
    let generator: MockGenerating
    let skippedModules: [String]

    func load(path: AbsolutePath, options: TuistGeneratedProjectOptions.GenerationOptions?) async throws -> Graph {
        try await generator.load(path: path, options: options)
    }

    func loadWithEnvironment(
        path: AbsolutePath,
        options: TuistGeneratedProjectOptions.GenerationOptions?
    ) async throws -> (Graph, MapperEnvironment) {
        try await generator.loadWithEnvironment(path: path, options: options)
    }

    func generate(path: AbsolutePath, options: TuistGeneratedProjectOptions.GenerationOptions?) async throws -> AbsolutePath {
        try await generator.generate(path: path, options: options)
    }

    func generateWithGraph(
        path: AbsolutePath,
        options: TuistGeneratedProjectOptions.GenerationOptions?
    ) async throws -> (AbsolutePath, Graph, MapperEnvironment) {
        _ = await TestImpactSelector.current?.decide(modules: [], skippedModules: skippedModules, platform: nil) { _ in [] }
        return try await generator.generateWithGraph(path: path, options: options)
    }
}

@Suite(.coverageAttribution)
struct TestServiceDirtyCheckoutDetailTests {
    @Test func namesUpToFiveDirtyFilesAndCountsTheRest() {
        #expect(TestService.dirtyDetail([]) == nil)
        #expect(TestService.dirtyDetail(["b.swift", "a.swift"]) == "a.swift, b.swift")
        #expect(
            TestService.dirtyDetail(["g", "f", "e", "d", "c", "b", "a"].map { "\($0).swift" })
                == "a.swift, b.swift, c.swift, d.swift, e.swift and 2 more"
        )
        #expect(TestService.dirtyDetail((1 ... 5).map { "\($0).swift" })?.contains("more") == false)
    }

    @Test func reportsEveryFallbackAsAWarningNamingItsCause() throws {
        let warnings = AlertController.$current.withValue(AlertController()) {
            TestService.logTestImpactOutcome(.fallback(
                runID: "run",
                reason: .trackedFileChanged,
                matchedPath: "App/Config.xcconfig",
                dirtyPaths: ["App/Config.xcconfig", "README.md"]
            ))
            TestService.logTestImpactOutcome(.fallback(
                runID: "run",
                reason: .dirtyCheckout,
                matchedPath: nil,
                dirtyPaths: ["g", "f", "e", "d", "c", "b", "a"].map { "\($0).swift" }
            ))
            TestService.logTestImpactOutcome(.fallback(runID: "run", reason: .noBaseline, matchedPath: nil))
            TestService.logTestImpactOutcome(.selected(
                TestImpactSelection(runID: "run", requested: 2, selected: 1, skipped: 1, skippedTests: []),
                skippedModules: []
            ))
            TestService.logTestImpactOutcome(nil)
            return AlertController.current.warnings().map { $0.message.plain() }
        }

        try #require(warnings.count == 3)
        #expect(warnings[0].contains("tracked_file_changed (App/Config.xcconfig)"))
        #expect(warnings[0].contains("App/Config.xcconfig, README.md"))
        #expect(warnings[1].contains("dirty_checkout"))
        #expect(warnings[1].contains("a.swift, b.swift, c.swift, d.swift, e.swift and 2 more"))
        #expect(warnings[2].contains("no_baseline"))
    }
}
