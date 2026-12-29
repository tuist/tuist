import FileSystem
import Foundation
import Mockable
import Path
import TuistAlert
import TuistAutomation
import TuistCI
import TuistConfig
import TuistCore
import TuistEnvironment
import TuistGit
import TuistLoader
import TuistLogging
import TuistRootDirectoryLocator
import TuistServer
import TuistSupport
import TuistXCActivityLog
import TuistXcodeProjectOrWorkspacePathLocator
import TuistXCResultService
import XCResultParser

public enum UploadResultBundleServiceError: Equatable, LocalizedError {
    case missingFullHandle
    case bundleMissingInfoPlist(AbsolutePath)
    case resultBundleCouldNotBeParsed

    public var errorDescription: String? {
        switch self {
        case .missingFullHandle:
            return
                "The 'Tuist.swift' file is missing a fullHandle. See how to set up a Tuist project at: https://tuist.dev/en/docs/guides/server/accounts-and-projects#projects"
        case .resultBundleCouldNotBeParsed:
            return "The result bundle could not be parsed locally for credential-free publishing."
        case let .bundleMissingInfoPlist(path):
            return
                "The xcresult bundle at \(path.pathString) is missing 'Info.plist' — xcodebuild did not finish populating it (the test action was likely interrupted or failed before producing results). Skipping upload."
        }
    }
}

@Mockable
public protocol UploadResultBundleServicing {
    func uploadTestSummary(
        testSummary: TestSummary,
        resultBundlePath: AbsolutePath?,
        projectDerivedDataDirectory: AbsolutePath?,
        config: Tuist,
        shardPlanId: String?,
        shardIndex: Int?,
        onlyTestIdentifiers: [String],
        skipTestIdentifiers: [String],
        stressNewTests: Components.Schemas.StressNewTestsResult?
    ) async throws -> Components.Schemas.RunsTest

    func uploadResultBundle(
        resultBundlePath: AbsolutePath,
        config: Tuist,
        quarantinedTests: [TestIdentifier],
        buildRunId: String?,
        shardPlanId: String?,
        shardIndex: Int?,
        onlyTestIdentifiers: [String],
        skipTestIdentifiers: [String],
        stressNewTests: Components.Schemas.StressNewTestsResult?,
        stressResultBundlePaths: [AbsolutePath],
        scheme: String?
    ) async throws -> Components.Schemas.RunsTest
}

public struct UploadResultBundleService: UploadResultBundleServicing {
    private let machineEnvironment: MachineEnvironmentRetrieving
    private let createTestService: CreateTestServicing
    private let gitHistoryService: GitHistoryServicing
    private let coverageUploadService: CoverageUploadServicing
    private let createCrashReportService: CreateCrashReportServicing
    private let createTestCaseRunAttachmentService: CreateTestCaseRunAttachmentServicing
    private let dateService: DateServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let gitController: GitControlling
    private let ciController: CIControlling
    private let xcodeBuildController: XcodeBuildControlling
    private let rootDirectoryLocator: RootDirectoryLocating
    private let xcActivityLogController: XCActivityLogControlling
    private let analyticsArtifactUploadService: AnalyticsArtifactUploadServicing
    private let fileSystem: FileSysteming
    private let xcresultToolController: XCResultToolControlling
    private let xcResultService: XCResultServicing
    private let serverAuthenticationController: ServerAuthenticationControlling

    public init(
        machineEnvironment: MachineEnvironmentRetrieving = MachineEnvironment.shared,
        createTestService: CreateTestServicing = CreateTestService(),
        gitHistoryService: GitHistoryServicing = GitHistoryService(),
        coverageUploadService: CoverageUploadServicing = CoverageUploadService(),
        createCrashReportService: CreateCrashReportServicing = CreateCrashReportService(),
        createTestCaseRunAttachmentService: CreateTestCaseRunAttachmentServicing = CreateTestCaseRunAttachmentService(),
        dateService: DateServicing = DateService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        gitController: GitControlling = GitController(),
        ciController: CIControlling = CIController(),
        xcodeBuildController: XcodeBuildControlling = XcodeBuildController(),
        rootDirectoryLocator: RootDirectoryLocating = RootDirectoryLocator(),
        xcActivityLogController: XCActivityLogControlling = XCActivityLogController(),
        analyticsArtifactUploadService: AnalyticsArtifactUploadServicing = AnalyticsArtifactUploadService(),
        fileSystem: FileSysteming = FileSystem(),
        xcresultToolController: XCResultToolControlling = XCResultToolController(),
        xcResultService: XCResultServicing = XCResultService(),
        serverAuthenticationController: ServerAuthenticationControlling = ServerAuthenticationController()
    ) {
        self.machineEnvironment = machineEnvironment
        self.createTestService = createTestService
        self.gitHistoryService = gitHistoryService
        self.coverageUploadService = coverageUploadService
        self.createCrashReportService = createCrashReportService
        self.createTestCaseRunAttachmentService = createTestCaseRunAttachmentService
        self.dateService = dateService
        self.serverEnvironmentService = serverEnvironmentService
        self.gitController = gitController
        self.ciController = ciController
        self.xcodeBuildController = xcodeBuildController
        self.rootDirectoryLocator = rootDirectoryLocator
        self.xcActivityLogController = xcActivityLogController
        self.analyticsArtifactUploadService = analyticsArtifactUploadService
        self.fileSystem = fileSystem
        self.xcresultToolController = xcresultToolController
        self.xcResultService = xcResultService
        self.serverAuthenticationController = serverAuthenticationController
    }

    public func uploadTestSummary(
        testSummary: TestSummary,
        resultBundlePath: AbsolutePath? = nil,
        projectDerivedDataDirectory: AbsolutePath?,
        config: Tuist,
        shardPlanId: String? = nil,
        shardIndex: Int? = nil,
        onlyTestIdentifiers: [String] = [],
        skipTestIdentifiers: [String] = [],
        stressNewTests: Components.Schemas.StressNewTestsResult? = nil
    ) async throws -> Components.Schemas.RunsTest {
        let rootDirectory = try await rootDirectory()
        let currentWorkingDirectory = try await Environment.current.currentWorkingDirectory()
        let gitInfoDirectory = rootDirectory ?? currentWorkingDirectory

        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)
        let networkPublishing = try await ServerReportPublishingMode.usesNetworkTrust(
            serverURL: serverURL, authenticationController: serverAuthenticationController
        )

        guard let fullHandle = config.fullHandle else {
            throw UploadResultBundleServiceError.missingFullHandle
        }

        // Prefer the snapshot-restored buildRunId from RunMetadataStorage (set in the split
        // build/test topology where the test phase reads the build phase's run-metadata
        // snapshot). Fall back to the local activity log when the test phase shares
        // DerivedData with the build phase.
        var buildRunId: String? = await RunMetadataStorage.current.buildRunId
        if buildRunId == nil,
           let projectDerivedDataDirectory,
           let mostRecentActivityLogFile = try await xcActivityLogController.mostRecentActivityLogFile(
               projectDerivedDataDirectory: projectDerivedDataDirectory
           )
        {
            buildRunId = mostRecentActivityLogFile.path.basenameWithoutExt
        }

        // The server that receives a locally processed run has no Xcode to read the coverage
        // with, so the client reads it: the `llvm-cov` export the run wrote into the bundle, or
        // the bundle's report through the same parser the server runs on a bundle.
        // The execution modes were recorded into the bundle after the summary was parsed.
        var testSummary = testSummary
        if !networkPublishing, let resultBundlePath {
            let bundle = URL(fileURLWithPath: resultBundlePath.pathString)
            testSummary = testSummary
                .applying(executionModes: TestExecutionModes.read(fromResultBundle: bundle))
        }
        var coverage: TestRunCoverage?
        var testRunId: String?
        var manifest: XcodeCoverageManifest?
        let coveragePaths = await coveragePaths(config: config, repository: gitInfoDirectory)
        if !networkPublishing, let resultBundlePath {
            manifest = await coverageManifest(
                resultBundlePath: resultBundlePath,
                config: config,
                rootDirectory: gitInfoDirectory,
                coveragePaths: coveragePaths,
                onlyTestIdentifiers: onlyTestIdentifiers,
                skipTestIdentifiers: skipTestIdentifiers
            )
        }
        if let resultBundlePath, let manifest {
            // The evidence's paths are the compiler's; the manifest is what ties them to the
            // repository, as it does for the coverage itself.
            testSummary = testSummary.applying(
                coverageEvidence: TestCoverageEvidence
                    .read(fromResultBundle: URL(fileURLWithPath: resultBundlePath.pathString))?
                    .inRepository(manifest: manifest)
            )
            if let prepared = await coverageUploadService.prepare(
                resultBundlePath: resultBundlePath,
                manifest: manifest,
                fullHandle: fullHandle,
                serverURL: serverURL,
                testRunId: nil,
                paths: coveragePaths.patterns
            ) {
                coverage = prepared.coverage
                testRunId = prepared.testRunId
            }
            // Evidence too large to send inline goes up first, under the run's id, and the run
            // names it beside its coverage; otherwise it stays in the run's request.
            if let evidence = testSummary.coverageEvidence, coverage != nil {
                let runId = testRunId ?? UUID().uuidString.lowercased()
                let coverageSize = (try? JSONEncoder().encode(coverage?.files ?? []).count) ?? 0
                if let key = await coverageUploadService.uploadEvidence(
                    evidence,
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    testRunId: runId,
                    budget: Self.reportBodyLimitBytes - coverageSize
                ) {
                    testRunId = runId
                    coverage?.evidenceStorageKey = key
                }
            }
        }

        // A run with no bundle and no modules is one coverage-based test selection skipped entirely
        // (`tuist xcodebuild test`), which measured nothing on purpose.
        let testImpactRunId = await RunMetadataStorage.current.testImpactRunId
        var coverageEnabled: Bool? = networkPublishing ? nil : resultBundlePath.map { _ in manifest != nil }
        if !networkPublishing, resultBundlePath == nil, testSummary.testModules.isEmpty, testImpactRunId != nil {
            coverageEnabled = Self.uploadsCoverage(config: config)
            coverage = TestService.skippedRunCoverage(coverageEnabled: coverageEnabled, testImpactRunId: testImpactRunId)
        }

        let gitInfo = try await gitController.gitInfo(workingDirectory: gitInfoDirectory)
        let ciInfo = ciController.ciInfo()
        // Before the run is created: ingestion reads which commits the default branch reached.
        let gitHistory = networkPublishing ? nil : await gitHistoryService.sync(
            gitInfo: gitInfo,
            workingDirectory: gitInfoDirectory,
            fullHandle: fullHandle,
            serverURL: serverURL,
            coverage: Self.uploadsCoverage(config: config)
        )
        let test = try await createTestService.createTest(
            fullHandle: fullHandle,
            serverURL: serverURL,
            id: testRunId,
            testSummary: testSummary,
            buildRunId: networkPublishing ? nil : buildRunId,
            gitBranch: gitInfo.branch,
            gitCommitSHA: gitInfo.sha,
            gitRef: gitInfo.ref,
            gitRemoteURLOrigin: networkPublishing ? nil : gitInfo.remoteURLOrigin,
            isCI: Environment.current.isCI,
            modelIdentifier: machineEnvironment.modelIdentifier(),
            macOSVersion: machineEnvironment.macOSVersion,
            xcodeVersion: try await xcodeBuildController.version()?.description,
            ciRunId: ciInfo?.runId,
            ciProjectHandle: ciInfo?.projectHandle,
            ciHost: ciInfo?.host,
            ciProvider: ciInfo?.provider,
            shardPlanId: networkPublishing ? nil : shardPlanId,
            shardIndex: networkPublishing ? nil : shardIndex,
            onlyTestIdentifiers: networkPublishing ? [] : onlyTestIdentifiers,
            skipTestIdentifiers: networkPublishing ? [] : skipTestIdentifiers,
            stressNewTests: networkPublishing ? nil : stressNewTests,
            gitHistory: gitHistory?.payload,
            coverage: coverage,
            // A run collected coverage when its bundle has some Tuist uploads. Without a bundle
            // it can't be told, unless selection skipped the run.
            coverageEnabled: coverageEnabled,
            testImpactRunId: testImpactRunId
        )
        if !networkPublishing {
            await gitHistoryService.uploadFiles(
                gitHistory,
                workingDirectory: gitInfoDirectory,
                fullHandle: fullHandle,
                serverURL: serverURL,
                coverage: Self.uploadsCoverage(config: config)
            )
            let testCaseRunsByIdentity = testCaseRunsByIdentity(testCaseRuns: test.test_case_runs)
            await testSummary.testCases.forEach(context: .concurrent) { testCase in
                await uploadAttachments(
                    for: testCase,
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    testCaseRunsByIdentity: testCaseRunsByIdentity
                )
            }
        }

        await RunMetadataStorage.current.update(testRunId: test.id)

        return test
    }

    private func uploadAttachments(
        for testCase: TestCase,
        fullHandle: String,
        serverURL: URL,
        testCaseRunsByIdentity: [String: Components.Schemas.RunsTest.test_case_runsPayloadPayload]
    ) async {
        guard !testCase.attachments.isEmpty else { return }

        let identityKey = testCaseRunIdentityKey(
            moduleName: testCase.module ?? "",
            suiteName: testCase.testSuite ?? "",
            name: testCase.name
        )
        guard let run = testCaseRunsByIdentity[identityKey] else { return }

        await testCase.attachments.forEach(context: .serial) { attachment in
            do {
                let argumentId: String? = attachment.argumentName.flatMap { argName in
                    run.arguments?.first(where: { $0.name == argName })?.id
                }
                let testCaseRunAttachmentId = try await createTestCaseRunAttachmentService.createAttachment(
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    testCaseRunId: run.id,
                    fileName: attachment.fileName,
                    filePath: attachment.filePath,
                    repetitionNumber: attachment.repetitionNumber,
                    testCaseRunArgumentId: argumentId
                )
                if let crashReport = testCase.crashReport,
                   crashReport.filePath == attachment.filePath
                {
                    try await createCrashReportService.createCrashReport(
                        fullHandle: fullHandle,
                        serverURL: serverURL,
                        crashReport: crashReport,
                        testCaseRunId: run.id,
                        testCaseRunAttachmentId: testCaseRunAttachmentId
                    )
                }
                try await fileSystem.remove(attachment.filePath)
            } catch {
                Logger.current
                    .warning("Failed to upload attachment \(attachment.fileName): \(error.localizedDescription)")
            }
        }
    }

    private func writeQuarantinedTests(
        _ quarantinedTests: [TestIdentifier],
        to resultBundlePath: AbsolutePath
    ) async throws {
        let entries = quarantinedTests.map { test in
            QuarantinedTestEntry(
                target: test.target,
                class: test.class,
                method: test.method
            )
        }
        let filePath = resultBundlePath.appending(component: "quarantined_tests.json")
        try await fileSystem.writeAsJSON(entries, at: filePath)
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
}

extension UploadResultBundleService {
    public func uploadResultBundle(
        resultBundlePath: AbsolutePath,
        config: Tuist,
        quarantinedTests: [TestIdentifier] = [],
        buildRunId: String? = nil,
        shardPlanId: String? = nil,
        shardIndex: Int? = nil,
        onlyTestIdentifiers: [String] = [],
        skipTestIdentifiers: [String] = [],
        stressNewTests: Components.Schemas.StressNewTestsResult? = nil,
        stressResultBundlePaths: [AbsolutePath] = [],
        scheme: String? = nil
    ) async throws -> Components.Schemas.RunsTest {
        guard let fullHandle = config.fullHandle else {
            throw UploadResultBundleServiceError.missingFullHandle
        }

        // Older Xcode versions dropped a `<name>` → `<name>.xcresult` symlink
        // alongside the bundle when `-resultBundlePath` was given without an
        // extension, and callers might still pass such a path through
        // `--result-bundle-path`. Resolve any symlink so the archiver zips the
        // real directory, not the pointer.
        let resolvedResultBundlePath = try await fileSystem.resolveSymbolicLink(resultBundlePath)

        // A populated xcresult bundle has Info.plist at its root. If it's
        // missing, xcodebuild was interrupted before writing results — uploading
        // the empty skeleton just produces a 5-attempt failure on the server side
        // and a Sentry alert for nothing actionable.
        let infoPlistPath = resolvedResultBundlePath.appending(component: "Info.plist")
        if !(try await fileSystem.exists(infoPlistPath)) {
            throw UploadResultBundleServiceError.bundleMissingInfoPlist(resolvedResultBundlePath)
        }

        if !quarantinedTests.isEmpty {
            try await writeQuarantinedTests(quarantinedTests, to: resolvedResultBundlePath)
        }

        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)
        if try await ServerReportPublishingMode.usesNetworkTrust(
            serverURL: serverURL, authenticationController: serverAuthenticationController
        ) {
            guard let summary = try await xcResultService.parse(
                path: resolvedResultBundlePath, rootDirectory: try await rootDirectory()
            ) else { throw UploadResultBundleServiceError.resultBundleCouldNotBeParsed }
            return try await uploadTestSummary(
                testSummary: summary, resultBundlePath: resolvedResultBundlePath,
                projectDerivedDataDirectory: nil, config: config,
                onlyTestIdentifiers: onlyTestIdentifiers, skipTestIdentifiers: skipTestIdentifiers
            )
        }

        let rootDirectory = try await rootDirectory()
        let currentWorkingDirectory = try await Environment.current.currentWorkingDirectory()
        let gitInfoDirectory = rootDirectory ?? currentWorkingDirectory

        let testRunId = UUID().uuidString.lowercased()

        // The client reads the coverage, as local mode does: the `llvm-cov` export the run wrote,
        // or the bundle's own report through xccov. The per-test evidence goes up through its own
        // upload whatever its size, and the run names both, so the bundle carries neither. Only
        // when the client could read no coverage or the evidence upload failed does the bundle
        // keep the manifest (and the evidence it ties to the repository) for the server to read,
        // as it does for older clients.
        var coverage: TestRunCoverage?
        var coverageEvidence: TestCoverageEvidence?
        let coverageManifestPath = resolvedResultBundlePath.appending(component: XcodeCoverageManifest.fileName)
        let coverageEvidencePath = resolvedResultBundlePath.appending(component: TestCoverageEvidence.fileName)
        let coveragePaths = await coveragePaths(config: config, repository: gitInfoDirectory)
        let manifest = await coverageManifest(
            resultBundlePath: resolvedResultBundlePath,
            config: config,
            rootDirectory: gitInfoDirectory,
            coveragePaths: coveragePaths,
            onlyTestIdentifiers: onlyTestIdentifiers,
            skipTestIdentifiers: skipTestIdentifiers
        )
        if let manifest {
            coverage = await coverageUploadService.prepare(
                resultBundlePath: resolvedResultBundlePath,
                manifest: manifest,
                fullHandle: fullHandle,
                serverURL: serverURL,
                testRunId: testRunId,
                paths: coveragePaths.patterns
            )?.coverage
            // The export is the client's intermediate, not part of the bundle it uploads.
            let export = resolvedResultBundlePath.appending(component: CoverageExport.fileName)
            if try await fileSystem.exists(export) { try await fileSystem.remove(export) }

            let evidence = TestCoverageEvidence
                .read(fromResultBundle: URL(fileURLWithPath: resolvedResultBundlePath.pathString))?
                .inRepository(manifest: manifest)
            if coverage != nil, let evidence,
               let key = await coverageUploadService.uploadEvidence(
                   evidence,
                   fullHandle: fullHandle,
                   serverURL: serverURL,
                   testRunId: testRunId,
                   budget: 0
               )
            {
                coverage?.evidenceStorageKey = key
                coverageEvidence = evidence
            }

            // Evidence that didn't go up (none recorded, an upload that failed, a server without
            // evidence uploads) stays in the bundle for the server to read.
            if coverage != nil, evidence == nil || coverageEvidence != nil {
                for path in [coverageManifestPath, coverageEvidencePath] where try await fileSystem.exists(path) {
                    try await fileSystem.remove(path)
                }
            } else {
                try await fileSystem.writeAsJSON(
                    XcodeCoverageManifest(
                        rootDirectories: manifest.rootDirectories,
                        partial: manifest.partial,
                        files: manifest.files,
                        clientReported: coverage != nil,
                        paths: manifest.paths
                    ),
                    at: coverageManifestPath
                )
            }
        } else if try await fileSystem.exists(coverageManifestPath) {
            // An earlier upload of this bundle wrote one; the server reads coverage from whatever
            // manifest the bundle carries.
            try await fileSystem.remove(coverageManifestPath)
        }
        let gitInfo = try await gitController.gitInfo(workingDirectory: gitInfoDirectory)
        let ciInfo = ciController.ciInfo()
        // Before the run is created: ingestion reads which commits the default branch reached.
        let gitHistory = await gitHistoryService.sync(
            gitInfo: gitInfo,
            workingDirectory: gitInfoDirectory,
            fullHandle: fullHandle,
            serverURL: serverURL,
            coverage: Self.uploadsCoverage(config: config)
        )

        try await analyticsArtifactUploadService.uploadResultBundle(
            resolvedResultBundlePath,
            fullHandle: fullHandle,
            commandEventId: testRunId,
            serverURL: serverURL
        )

        // The gate's pass wrote its own bundle. It goes up under the same run id, so the
        // server can fold its executions into the test cases they belong to when it parses
        // the run's own. A failure here costs the gate's per-execution detail and nothing
        // else: the run and the gate's verdict are reported either way.
        var stressNewTests = stressNewTests
        if !stressResultBundlePaths.isEmpty {
            do {
                try await analyticsArtifactUploadService.uploadStressResultBundle(
                    mergedStressResultBundle(stressResultBundlePaths),
                    fullHandle: fullHandle,
                    commandEventId: testRunId,
                    serverURL: serverURL
                )
                stressNewTests?.has_result_bundle = true
            } catch {
                AlertController.current.warning(
                    .alert("Failed to upload the stress gate's results: \(error.localizedDescription)")
                )
            }
        }

        let test = try await createTestService.createTest(
            fullHandle: fullHandle,
            serverURL: serverURL,
            id: testRunId,
            // The scheme the run was asked for, so the coverage published with the run carries it:
            // the server reads the rest off the bundle later, and the coverage is published now.
            testSummary: TestSummary(
                testPlanName: scheme,
                status: .processing,
                duration: 0,
                testModules: []
            )
            // Only what stays beside the uploaded scopes is sent: the run names the upload.
            .applying(coverageEvidence: coverageEvidence),
            buildRunId: buildRunId,
            gitBranch: gitInfo.branch,
            gitCommitSHA: gitInfo.sha,
            gitRef: gitInfo.ref,
            gitRemoteURLOrigin: gitInfo.remoteURLOrigin,
            isCI: Environment.current.isCI,
            modelIdentifier: machineEnvironment.modelIdentifier(),
            macOSVersion: machineEnvironment.macOSVersion,
            xcodeVersion: try await xcodeBuildController.version()?.description,
            ciRunId: ciInfo?.runId,
            ciProjectHandle: ciInfo?.projectHandle,
            ciHost: ciInfo?.host,
            ciProvider: ciInfo?.provider,
            shardPlanId: shardPlanId,
            shardIndex: shardIndex,
            onlyTestIdentifiers: onlyTestIdentifiers,
            skipTestIdentifiers: skipTestIdentifiers,
            stressNewTests: stressNewTests,
            gitHistory: gitHistory?.payload,
            coverage: coverage,
            coverageEnabled: manifest != nil,
            testImpactRunId: await RunMetadataStorage.current.testImpactRunId
        )
        await gitHistoryService.uploadFiles(
            gitHistory,
            workingDirectory: gitInfoDirectory,
            fullHandle: fullHandle,
            serverURL: serverURL,
            coverage: Self.uploadsCoverage(config: config)
        )

        return test
    }

    private func testCaseRunsByIdentity(
        testCaseRuns: [Components.Schemas.RunsTest.test_case_runsPayloadPayload]
    ) -> [String: Components.Schemas.RunsTest.test_case_runsPayloadPayload] {
        testCaseRuns.reduce(into: [:]) { result, run in
            let key = testCaseRunIdentityKey(moduleName: run.module_name, suiteName: run.suite_name, name: run.name)
            result[key] = run
        }
    }

    private func testCaseRunIdentityKey(moduleName: String, suiteName: String, name: String) -> String {
        if suiteName.isEmpty {
            return "\(moduleName)/\(name)"
        } else {
            return "\(moduleName)/\(suiteName)/\(name)"
        }
    }
}

private struct QuarantinedTestEntry: Codable {
    let target: String
    let `class`: String?
    let method: String?
}

extension UploadResultBundleService {
    /// Source files whose Git blobs the manifest records: what the compiler instruments for
    /// coverage in Xcode projects.
    static let coverageSourceExtensions: Set<String> = [
        "swift", "m", "mm", "c", "cc", "cp", "cpp", "cxx", "c++", "h", "hh", "hpp", "hxx", "inl",
    ]

    /// Nil when the bundle has no coverage, which is every run that did not enable it. Coverage
    /// only enriches a run, so a manifest that cannot be built costs the run its coverage and
    /// nothing else.
    /// The project's coverage paths, repository-relative, with the local Swift packages of the
    /// graph the run loaded (restored from the build's snapshot in a split build and test).
    private func coveragePaths(config: Tuist, repository: AbsolutePath) async -> CoveragePaths {
        CoveragePaths(
            configured: config.testInsights.coverage.paths,
            packageDirectories: CoveragePaths.localPackageDirectories(graph: await RunMetadataStorage.current.graph),
            repository: repository
        )
    }

    private func coverageManifest(
        resultBundlePath: AbsolutePath,
        config: Tuist,
        rootDirectory: AbsolutePath,
        coveragePaths: CoveragePaths,
        onlyTestIdentifiers: [String],
        skipTestIdentifiers: [String]
    ) async -> XcodeCoverageManifest? {
        guard Self.uploadsCoverage(config: config) else { return nil }
        do {
            // The run's `llvm-cov` export lists what it covered; without one, the bundle's report.
            let export = resultBundlePath.appending(component: CoverageExport.fileName)
            let coveredFilePaths: [String]
            if try await fileSystem.exists(export) {
                coveredFilePaths = try CoverageExport.paths(of: export)
            } else if let reported = try await xcResultService.coveredFilePaths(path: resultBundlePath) {
                coveredFilePaths = reported
            } else {
                return nil
            }

            // Test products built in another checkout carry that checkout: the compiler embedded its
            // paths, and only the build knows which blobs it compiled. The current checkout may be
            // at other content, so its blobs are never used for those products. The build records
            // its checkout as Git reports it, so the spelling the compiler used, when it went through a
            // symlink, comes from the covered files as it does for the current checkout.
            let buildSources = await RunMetadataStorage.current.coverageBuildSources
            var rootSpellings = buildSources?.rootDirectories ?? []
            let buildRoots = rootSpellings.filter { $0 != XcodeCoverageManifest.sourceRootPlaceholder }
                .compactMap { try? AbsolutePath(validating: $0) }
            for root in [rootDirectory] + buildRoots {
                // Resolving a path is a few syscalls, and an earlier root has tied most of them.
                let untied = coveredFilePaths.filter { path in !rootSpellings.contains { path.hasPrefix($0 + "/") } }
                for spelling in Self.rootSpellings(of: root, coveredFilePaths: untied)
                    where !rootSpellings.contains(spelling)
                {
                    rootSpellings.append(spelling)
                }
            }
            let coveredPaths = Set(coveredFilePaths.map { Self.relativize($0, to: rootSpellings) })
            if !coveredPaths.isEmpty, coveredPaths.allSatisfy({ $0.hasPrefix("/") }) {
                AlertController.current.warning(
                    .alert(
                        "None of the \(coveredPaths.count) files covered in \(resultBundlePath.pathString) are under \(rootSpellings.joined(separator: " or ")), so the run has no coverage. If the test products were built in another checkout, build them with 'tuist xcodebuild build-for-testing -testProductsPath' or 'tuist test --build-only' so Tuist records that checkout."
                    )
                )
            }
            let blobIds: [String: String]
            if let buildSources {
                blobIds = buildSources.files.filter { coveredPaths.contains($0.key) }
            } else if await gitController.isInGitRepository(workingDirectory: rootDirectory) {
                blobIds = try await gitController.sourceFileBlobIds(
                    workingDirectory: rootDirectory,
                    pathExtensions: Self.coverageSourceExtensions
                ).filter { coveredPaths.contains($0.key) }
            } else {
                blobIds = [:]
            }
            // The manifest lists the files coverage is tied to, so whoever reads the bundle's own
            // report, the server included, leaves the files outside the coverage paths out too.
            let matcher = CoveragePaths.Matcher(coveragePaths.patterns)
            let scopedBlobIds = coveragePaths.isEmpty ? blobIds : blobIds.filter { matcher.contains($0.key) }

            // The run's coverage only describes the tests that ran. A selective-testing hit is a
            // test target skipped because nothing it depends on changed.
            let selectiveTestingSkippedTargets = await RunMetadataStorage.current.selectiveTestingCacheItems.values
                .contains { $0.values.contains { $0.source != .miss } }
            let partial = !onlyTestIdentifiers.isEmpty || !skipTestIdentifiers.isEmpty || selectiveTestingSkippedTargets

            return XcodeCoverageManifest(
                rootDirectories: rootSpellings,
                partial: partial,
                files: scopedBlobIds.map { XcodeCoverageSourceFile(path: $0.key, gitBlobId: $0.value) }
                    .sorted { $0.path < $1.path },
                // The server's processor reads the bundle's evidence and has no other way to learn
                // the paths, so they travel with the files they scope.
                paths: coveragePaths.patterns
            )
        } catch {
            AlertController.current.warning(
                .alert("Failed to prepare the code coverage of \(resultBundlePath.pathString): \(error.localizedDescription)")
            )
            return nil
        }
    }

    /// The server holds a run's request to this size after inflating it.
    static let reportBodyLimitBytes = 50_000_000

    static let coverageUploadVariable = "TUIST_COVERAGE_UPLOAD"

    /// Whether the run does any coverage work: `Tuist.swift`'s `testInsights.coverage.upload`, off by
    /// default. The environment variable (`TUIST_COVERAGE_UPLOAD`, else `TUIST_TEST_COVERAGE`, which the Gradle plugin
    /// and Mix read too), when set, wins over `Tuist.swift`, so a single run or CI job can opt out of, or back into, a
    /// team-wide setting.
    static func uploadsCoverage(config: Tuist) -> Bool {
        let variable = [coverageUploadVariable, "TUIST_TEST_COVERAGE"].first { Environment.current.variables[$0] != nil }
        guard let variable else { return config.testInsights.coverage.upload }
        return Environment.current.isVariableTruthy(variable)
    }

    /// Every spelling of the root the covered files use. The compiler records the path the build
    /// was invoked through, which is not always the one Git reports: `/tmp` is `/private/tmp` on
    /// macOS, and a checkout can be reached through a symlink. A file whose canonical path is under
    /// the root contributes the prefix it was recorded with. A binary from the cache records its
    /// files under the placeholder instead of any checkout.
    static func rootSpellings(of root: AbsolutePath, coveredFilePaths: [String]) -> [String] {
        let canonicalRoot = canonical(root.pathString)
        var spellings = [root.pathString]
        if canonicalRoot != root.pathString { spellings.append(canonicalRoot) }
        spellings.append(XcodeCoverageManifest.sourceRootPlaceholder)

        for path in coveredFilePaths where path.hasPrefix("/") && !spellings.contains(where: { path.hasPrefix($0 + "/") }) {
            let resolved = canonical(path)
            guard resolved.hasPrefix(canonicalRoot + "/") else { continue }
            let relative = resolved.dropFirst(canonicalRoot.count)
            guard path.hasSuffix(relative) else { continue }
            spellings.append(String(path.dropLast(relative.count)))
        }
        return spellings
    }

    /// The path relative to the longest root spelling it lives under, the way the parser
    /// relativizes it, or the path unchanged.
    private static func relativize(_ path: String, to roots: [String]) -> String {
        for root in roots.sorted(by: { $0.count > $1.count }) where path.hasPrefix(root + "/") {
            return String(path.dropFirst(root.count + 1))
        }
        return path
    }

    /// `realpath` of the longest existing prefix with the rest appended, so a file the bundle
    /// names but the checkout no longer has still resolves through the directories that exist.
    private static func canonical(_ path: String) -> String {
        var existing = path
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing), existing != "/" {
            rest.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        guard let resolved = realpath(existing, nil) else { return path }
        defer { free(resolved) }
        let base = String(cString: resolved)
        guard !rest.isEmpty else { return base }
        return (base == "/" ? "" : base) + "/" + rest.joined(separator: "/")
    }

    /// One bundle for the server to parse. A run whose candidates were priced at different
    /// repetition counts ran a pass per count, and those are merged the same way the
    /// per-scheme bundles of a multi-scheme run are.
    private func mergedStressResultBundle(_ paths: [AbsolutePath]) async throws -> AbsolutePath {
        guard paths.count > 1 else { return paths[0] }
        let directory = try await fileSystem.makeTemporaryDirectory(prefix: "stress-new-tests-merged")
        let merged = directory.appending(component: "stress.xcresult")
        try await xcresultToolController.merge(paths, into: merged)
        return merged
    }
}
