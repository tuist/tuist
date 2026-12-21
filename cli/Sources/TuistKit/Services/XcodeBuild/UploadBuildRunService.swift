import FileSystem
import Foundation
import Mockable
import Path
import TuistAutomation
import TuistCASAnalytics
import TuistCI
import TuistConfig
import TuistCore
import TuistEnvironment
import TuistGit
import TuistLogging
import TuistMachineMetrics
import TuistServer
import TuistSupport
import TuistXCActivityLog
import TuistXcodeProjectOrWorkspacePathLocator

enum UploadBuildRunServiceError: Equatable, LocalizedError {
    case missingFullHandle

    var errorDescription: String? {
        switch self {
        case .missingFullHandle:
            return
                "The 'Tuist.swift' file is missing a fullHandle. See how to set up a Tuist project at: https://tuist.dev/en/docs/guides/server/accounts-and-projects#projects"
        }
    }
}

@Mockable
public protocol UploadBuildRunServicing {
    @discardableResult
    func uploadBuildRun(
        activityLogPath: AbsolutePath,
        projectPath: AbsolutePath,
        config: Tuist,
        scheme: String?,
        configuration: String?
    ) async throws -> URL
}

public struct UploadBuildRunService: UploadBuildRunServicing {
    private let fileSystem: FileSysteming
    private let buildMetadataObservations: [String: String]
    private let machineEnvironment: MachineEnvironmentRetrieving
    private let xcodeBuildController: XcodeBuildControlling
    private let createBuildService: CreateBuildServicing
    private let uploadBuildService: UploadBuildServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let gitController: GitControlling
    private let ciController: CIControlling
    private let generationMetadataStore: GenerationMetadataStoring
    private let xcodeProjectOrWorkspacePathLocator: XcodeProjectOrWorkspacePathLocating
    private let xcActivityLogController: XCActivityLogControlling
    private let serverAuthenticationController: ServerAuthenticationControlling

    public init(
        fileSystem: FileSysteming = FileSystem(),
        machineEnvironment: MachineEnvironmentRetrieving = MachineEnvironment.shared,
        xcodeBuildController: XcodeBuildControlling = XcodeBuildController(),
        createBuildService: CreateBuildServicing = CreateBuildService(),
        uploadBuildService: UploadBuildServicing = UploadBuildService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        gitController: GitControlling = GitController(),
        ciController: CIControlling = CIController(),
        generationMetadataStore: GenerationMetadataStoring = GenerationMetadataStore(),
        xcodeProjectOrWorkspacePathLocator: XcodeProjectOrWorkspacePathLocating = XcodeProjectOrWorkspacePathLocator(),
        xcActivityLogController: XCActivityLogControlling = XCActivityLogController(),
        serverAuthenticationController: ServerAuthenticationControlling = ServerAuthenticationController(),
        buildMetadataObservations: [String: String] = [:]
    ) {
        self.buildMetadataObservations = buildMetadataObservations
        self.fileSystem = fileSystem
        self.machineEnvironment = machineEnvironment
        self.xcodeBuildController = xcodeBuildController
        self.createBuildService = createBuildService
        self.uploadBuildService = uploadBuildService
        self.serverEnvironmentService = serverEnvironmentService
        self.gitController = gitController
        self.ciController = ciController
        self.generationMetadataStore = generationMetadataStore
        self.xcodeProjectOrWorkspacePathLocator = xcodeProjectOrWorkspacePathLocator
        self.xcActivityLogController = xcActivityLogController
        self.serverAuthenticationController = serverAuthenticationController
    }

    @discardableResult
    public func uploadBuildRun(
        activityLogPath: AbsolutePath,
        projectPath: AbsolutePath,
        config: Tuist,
        scheme: String? = nil,
        configuration: String? = nil
    ) async throws -> URL {
        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)
        guard let fullHandle = config.fullHandle else {
            throw UploadBuildRunServiceError.missingFullHandle
        }

        if try await ServerReportPublishingMode.usesNetworkTrust(
            serverURL: serverURL, authenticationController: serverAuthenticationController
        ) {
            let build = try await publishNetworkBuild(
                activityLogPath: activityLogPath, projectPath: projectPath,
                fullHandle: fullHandle, serverURL: serverURL, scheme: scheme, configuration: configuration
            )
            await RunMetadataStorage.current.update(buildRunURL: build.url)
            return build.url
        }

        let buildId = activityLogPath.basenameWithoutExt
        // Resolve the generated workspace so the key matches what `tuist generate` persisted, whether
        // the build entry point handed us the workspace (inspect build, xcodebuild build -workspace)
        // or a directory (bare xcodebuild build). `projectPath` itself stays the build's location.
        let generationWorkspacePath = (try? await xcodeProjectOrWorkspacePathLocator.locate(from: projectPath)) ?? projectPath
        let generationId = try? await generationMetadataStore.read(for: generationWorkspacePath)

        let build: ServerBuild = try await fileSystem.runInTemporaryDirectory(prefix: "build") { tempDirectory in
            let archivePath = try await bundleBuild(
                activityLogPath: activityLogPath,
                into: tempDirectory
            )
            try await uploadBuildService.uploadBuild(
                buildId: buildId,
                fullHandle: fullHandle,
                serverURL: serverURL,
                filePath: archivePath
            )

            let gitInfo = try await gitController.gitInfo(workingDirectory: projectPath)
            let ciInfo = ciController.ciInfo()
            let customMetadata = await readCustomMetadata(serverURL: serverURL)
            return try await createBuildService.createBuild(
                fullHandle: fullHandle,
                serverURL: serverURL,
                id: buildId,
                generationId: generationId,
                category: .incremental,
                configuration: configuration ?? Environment.current.variables["CONFIGURATION"],
                customMetadata: customMetadata,
                duration: 0,
                files: [],
                gitBranch: gitInfo.branch,
                gitCommitSHA: gitInfo.sha,
                gitRef: gitInfo.ref,
                gitRemoteURLOrigin: gitInfo.remoteURLOrigin,
                isCI: Environment.current.isCI,
                issues: [],
                modelIdentifier: machineEnvironment.modelIdentifier(),
                macOSVersion: machineEnvironment.macOSVersion,
                scheme: scheme ?? Environment.current.schemeName,
                targets: [],
                xcodeCacheUploadEnabled: config.xcodeCache.upload,
                xcodeVersion: try await xcodeBuildController.version()?.description,
                status: .processing,
                ciRunId: ciInfo?.runId,
                ciProjectHandle: ciInfo?.projectHandle,
                ciHost: ciInfo?.host,
                ciProvider: ciInfo?.provider,
                cacheableTasks: [],
                casOutputs: [],
                machineMetrics: []
            )
        }
        await RunMetadataStorage.current.update(buildRunURL: build.url)
        await BuildDependencyInventory.swiftPM(workspace: generationWorkspacePath.url).upload(
            fullHandle: fullHandle, serverURL: serverURL, buildID: build.id, authentication: serverAuthenticationController
        )
        return build.url
    }

    private func publishNetworkBuild(
        activityLogPath: AbsolutePath,
        projectPath: AbsolutePath,
        fullHandle: String,
        serverURL: URL,
        scheme: String?,
        configuration: String?
    ) async throws -> ServerBuild {
        let log = try await xcActivityLogController.parse(activityLogPath)
        let gitInfo = try await gitController.gitInfo(workingDirectory: projectPath)
        let ciInfo = ciController.ciInfo()
        let duration = max(0, log.mainSection.timeStoppedRecording - log.mainSection.timeStartedRecording)
        return try await createBuildService.createBuild(
            fullHandle: fullHandle,
            serverURL: serverURL,
            id: UUID().uuidString.lowercased(),
            generationId: nil,
            category: log.category,
            configuration: configuration ?? Environment.current.variables["CONFIGURATION"],
            customMetadata: await readCustomMetadata(serverURL: serverURL),
            duration: Int(duration * 1000),
            files: log.files,
            gitBranch: gitInfo.branch,
            gitCommitSHA: gitInfo.sha,
            gitRef: gitInfo.ref,
            gitRemoteURLOrigin: nil,
            isCI: Environment.current.isCI,
            issues: log.issues,
            modelIdentifier: machineEnvironment.modelIdentifier(),
            macOSVersion: machineEnvironment.macOSVersion,
            scheme: scheme ?? Environment.current.schemeName,
            targets: log.targets,
            xcodeCacheUploadEnabled: false,
            xcodeVersion: try await xcodeBuildController.version()?.description,
            status: log.buildStep.errorCount == 0 ? .success : .failure,
            ciRunId: ciInfo?.runId,
            ciProjectHandle: ciInfo?.projectHandle,
            ciHost: ciInfo?.host,
            ciProvider: ciInfo?.provider,
            cacheableTasks: log.cacheableTasks,
            casOutputs: log.casOutputs,
            machineMetrics: []
        )
    }

    private func bundleBuild(
        activityLogPath: AbsolutePath,
        into tempDirectory: AbsolutePath
    ) async throws -> AbsolutePath {
        let buildDirectory = tempDirectory.appending(component: "build")
        try await fileSystem.makeDirectory(at: buildDirectory)

        let xcactivitylogDir = buildDirectory.appending(component: "xcactivitylog")
        try await fileSystem.makeDirectory(at: xcactivitylogDir)
        try await fileSystem.copy(
            activityLogPath,
            to: xcactivitylogDir.appending(component: activityLogPath.basename)
        )

        let casAnalyticsDatabasePath = Environment.current.stateDirectory
            .appending(component: CASAnalyticsDatabase.databaseName)
        if try await fileSystem.exists(casAnalyticsDatabasePath) {
            // The proxy batches analytics writes into the WAL; fold it into the
            // main db file so this plain file copy observes every flushed row.
            try? CASAnalyticsDatabase.checkpoint(at: casAnalyticsDatabasePath)
            try await fileSystem.copy(
                casAnalyticsDatabasePath,
                to: buildDirectory.appending(component: "cas_analytics.db")
            )
        }

        if let casLogPath = casLogPath(), try await fileSystem.exists(casLogPath) {
            try? Self.copyTail(
                of: casLogPath,
                maxBytes: Self.casLogTailBytes,
                to: buildDirectory.appending(component: "cas.log")
            )
        }

        // Snapshot the metrics file under the sampler's shared lock so the copy is consistent
        // with the always-on daemon that keeps appending to it; an unlocked copy can capture a
        // mid-write file that the server later rejects with a bad CRC.
        try await MachineMetricsReader(fileSystem: fileSystem).snapshotMetricsFile(
            to: buildDirectory.appending(component: "machine_metrics.jsonl")
        )

        let zipPath = tempDirectory.appending(component: "build.zip")
        try await fileSystem.zipFileOrDirectoryContent(at: buildDirectory, to: zipPath)
        return zipPath
    }

    static let casLogTailBytes = 4 * 1024 * 1024

    /// The Xcode cache's diagnostic log, which records why a lookup missed or an upload was
    /// skipped. The plugin and proxy write it on CI only, to `TUIST_CAS_LOG` or `cas.log` in the
    /// state directory.
    private func casLogPath() -> AbsolutePath? {
        if let path = Environment.current.variables["TUIST_CAS_LOG"], !path.isEmpty {
            return try? AbsolutePath(validating: path)
        }
        return Environment.current.stateDirectory.appending(component: "cas.log")
    }

    /// Copies the last `maxBytes` of `source` to `destination`, starting at the first complete line.
    static func copyTail(of source: AbsolutePath, maxBytes: Int, to destination: AbsolutePath) throws {
        let handle = try FileHandle(forReadingFrom: source.url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try handle.seek(toOffset: start)
        var tail = try handle.readToEnd() ?? Data()
        if start > 0, let newline = tail.firstIndex(of: UInt8(ascii: "\n")) {
            tail = Data(tail[tail.index(after: newline)...])
        }
        try tail.write(to: destination.url)
    }

    private func readCustomMetadata(serverURL: URL) async -> BuildCustomMetadata {
        let env = Environment.current.variables
        var tags: [String] = []
        var values: [String: String] = [:]

        if let tagsString = env["TUIST_BUILD_TAGS"] {
            tags.append(
                contentsOf: tagsString.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            )
        }

        for (key, value) in env where key.hasPrefix("TUIST_BUILD_VALUE_") {
            let valueKey = String(key.dropFirst("TUIST_BUILD_VALUE_".count)).lowercased()
            values[valueKey] = value
        }

        if !buildMetadataObservations.isEmpty {
            values = await BuildMetadata.values(
                explicit: values, observations: buildMetadataObservations, serverURL: serverURL
            )
        }
        return BuildCustomMetadata(
            tags: tags,
            values: BuildCustomMetadata.valuesPayload(additionalProperties: values)
        )
    }
}
