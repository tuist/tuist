import ArgumentParser
import Foundation
import Mockable
import Path
import TuistAlert
import TuistCore
import TuistEnvironment
import TuistEnvironmentTesting
import TuistGit
import TuistJobSummary
import TuistLogging
import TuistProcess
import TuistServer
import TuistSupport
import TuistThreadSafe
import XCTest

@testable import TuistKit
@testable import TuistTesting

final class TrackableCommandTests: TuistTestCase {
    private var subject: TrackableCommand!
    private var backgroundProcessRunner: MockBackgroundProcessRunning!
    private var gitController: MockGitControlling!
    private var serverAuthenticationController: MockServerAuthenticationControlling!
    private var uploadAnalyticsService: MockUploadAnalyticsServicing!
    private var gitHubActionsJobSummaryService: MockGitHubActionsJobSummaryServicing!
    private var runReportService: MockRunReportServicing!

    override func setUp() {
        super.setUp()
        gitController = MockGitControlling()
        backgroundProcessRunner = MockBackgroundProcessRunning()
        serverAuthenticationController = MockServerAuthenticationControlling()
        uploadAnalyticsService = MockUploadAnalyticsServicing()
        gitHubActionsJobSummaryService = MockGitHubActionsJobSummaryServicing()
        runReportService = MockRunReportServicing()
        given(runReportService)
            .clearRunReport(at: .any)
            .willReturn()
        given(runReportService)
            .writeRunReport(.any, to: .any)
            .willReturn()
        given(backgroundProcessRunner)
            .runInBackground(.any, environment: .any)
            .willReturn()
        given(gitController)
            .isInGitRepository(workingDirectory: .any)
            .willReturn(false)

        given(gitController)
            .gitInfo(workingDirectory: .any)
            .willReturn(.test())

        given(uploadAnalyticsService)
            .upload(commandEvent: .any, fullHandle: .any, serverURL: .any, sessionDirectory: .any)
            .willReturn(.test())

        given(gitHubActionsJobSummaryService)
            .writeJobSummary(testRunReports: .any, buildRunReports: .any, runURL: .any)
            .willReturn()
    }

    override func tearDown() {
        subject = nil
        gitController = nil
        backgroundProcessRunner = nil
        serverAuthenticationController = nil
        uploadAnalyticsService = nil
        gitHubActionsJobSummaryService = nil
        runReportService = nil
        super.tearDown()
    }

    private func makeSubject(
        command: ParsableCommand? = nil,
        flag: Bool = true,
        shouldFail: Bool = false,
        analyticsRequired: Bool = false,
        commandArguments: [String] = ["cache", "warm"],
        uploadAnalyticsService: UploadAnalyticsServicing? = nil,
        bestEffortForegroundUploadTimeout: Duration = .seconds(15),
        runReportPath: String? = nil
    ) throws {
        let temporaryPath = try temporaryPath()
        subject = TrackableCommand(
            command: command ?? TestCommand(
                flag: flag,
                shouldFail: shouldFail,
                analyticsRequired: analyticsRequired,
                runReportPath: runReportPath
            ),
            commandArguments: commandArguments,
            clock: WallClock(),
            commandEventFactory: CommandEventFactory(
                gitController: gitController
            ),
            backgroundProcessRunner: backgroundProcessRunner,
            uploadAnalyticsService: uploadAnalyticsService ?? self.uploadAnalyticsService,
            serverAuthenticationController: serverAuthenticationController,
            gitHubActionsJobSummaryService: gitHubActionsJobSummaryService,
            runReportService: runReportService,
            bestEffortForegroundUploadTimeout: bestEffortForegroundUploadTimeout,
            sessionDirectory: temporaryPath
        )
    }

    // MARK: - Tests

    func test_whenCommandFails_uploadsEventWithExpectedInfo() async throws {
        // Given
        try makeSubject(flag: false, shouldFail: true)
        // When
        await XCTAssertThrowsSpecific(
            try await subject.run(
                fullHandle: "tuist/tuist",
                serverURL: .test(),
                shouldTrackAnalytics: true
            ),
            TestCommand.TestError.commandFailed
        )

        // Then
        verify(backgroundProcessRunner)
            .runInBackground(
                .matching { arguments in
                    arguments.contains("analytics-upload")
                },
                environment: .any
            )
            .called(1)
    }

    func test_whenPathIsInArguments() async throws {
        // Given
        try makeSubject(commandArguments: ["cache", "warm", "--path", "/my-path"])

        // When
        try await subject.run(fullHandle: "tuist/tuist", serverURL: .test(), shouldTrackAnalytics: true)

        // Then
        verify(backgroundProcessRunner)
            .runInBackground(.any, environment: .any)
            .called(1)
        verify(gitController)
            .gitInfo(workingDirectory: .value(try AbsolutePath(validating: "/my-path")))
            .called(0)
    }

    func test_whenPathIsInArguments_and_no_fullHandle_is_set() async throws {
        // Given
        try makeSubject(commandArguments: ["cache", "warm", "--path", "/my-path"])

        // When
        try await subject.run(fullHandle: nil, serverURL: .test(), shouldTrackAnalytics: true)

        // Then
        verify(backgroundProcessRunner)
            .runInBackground(.any, environment: .any)
            .called(0)
        verify(gitController)
            .isInGitRepository(workingDirectory: .value(try AbsolutePath(validating: "/my-path")))
            .called(0)
    }

    func test_whenPathIsNotInArguments() async throws {
        // Given
        try makeSubject(commandArguments: ["cache", "warm"])

        // When
        try await subject.run(fullHandle: "tuist/tuist", serverURL: .test(), shouldTrackAnalytics: true)

        // Then
        verify(backgroundProcessRunner)
            .runInBackground(.any, environment: .any)
            .called(1)
        verify(gitController)
            .gitInfo(workingDirectory: .any)
            .called(0)
    }

    func test_whenOptionalAuthenticationIsEnabled_forTrackedCommands_wraps_command_execution() async throws {
        // Given
        let recorder = AuthenticationConfigRecorder()
        ConfigObservingCommandState.recorder = recorder
        ConfigObservingCommandState.analyticsRequired = true
        let command = ConfigObservingCommand()
        try makeSubject(command: command)

        // When
        try await subject.run(
            fullHandle: nil,
            serverURL: nil,
            shouldTrackAnalytics: false,
            optionalAuthentication: true
        )

        // Then
        let recordedValues = await recorder.values()
        XCTAssertEqual(recordedValues, [true])
    }

    func test_whenOptionalAuthenticationIsEnabled_andNoToken_skipsForegroundUpload() async throws {
        // Given
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .any, refreshIfNeeded: .any)
            .willReturn(nil)
        try makeSubject(analyticsRequired: true)

        // When
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true,
            optionalAuthentication: true
        )

        // Then
        verify(uploadAnalyticsService)
            .upload(commandEvent: .any, fullHandle: .any, serverURL: .any, sessionDirectory: .any)
            .called(0)
        verify(backgroundProcessRunner)
            .runInBackground(.any, environment: .any)
            .called(0)
    }

    func test_whenOptionalAuthenticationIsEnabled_andTokenIsAvailable_uploadsRunMetadata() async throws {
        // Given
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .any, refreshIfNeeded: .any)
            .willReturn(.project("token"))
        try makeSubject(analyticsRequired: true)

        // When
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true,
            optionalAuthentication: true
        )

        // Then
        verify(uploadAnalyticsService)
            .upload(commandEvent: .any, fullHandle: .any, serverURL: .any, sessionDirectory: .any)
            .called(1)
    }

    func test_whenOptionalAuthenticationIsEnabled_andTokenExpiredDuringTheRun_refreshesAndUploadsRunMetadata() async throws {
        // Given: the access token expired while the command ran (user tokens
        // live 10 minutes), and the refresh token can still renew it.
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .any, refreshIfNeeded: .value(false))
            .willReturn(nil)
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .any, refreshIfNeeded: .value(true))
            .willReturn(.user(accessToken: .test(token: "refreshed"), refreshToken: .test(token: "refresh")))
        try makeSubject(analyticsRequired: true)

        // When
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true,
            optionalAuthentication: true
        )

        // Then
        verify(uploadAnalyticsService)
            .upload(commandEvent: .any, fullHandle: .any, serverURL: .any, sessionDirectory: .any)
            .called(1)
    }

    func test_whenRunMetadataUploadTimesOut_doesNotFailCommand() async throws {
        // Given
        uploadAnalyticsService.reset()
        given(uploadAnalyticsService)
            .upload(commandEvent: .any, fullHandle: .any, serverURL: .any, sessionDirectory: .any)
            .willThrow(URLError(.timedOut))
        try makeSubject(analyticsRequired: true)

        // When/Then
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true
        )
    }

    func test_whenRunMetadataCreationFails_doesNotFailCommand() async throws {
        // Given
        gitController.reset()
        given(gitController)
            .gitInfo(workingDirectory: .any)
            .willThrow(NSError(domain: "TestDomain", code: 525))
        try makeSubject(analyticsRequired: true)

        // When/Then
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true
        )

        verify(uploadAnalyticsService)
            .upload(commandEvent: .any, fullHandle: .any, serverURL: .any, sessionDirectory: .any)
            .called(0)
    }

    func test_whenCommandConfigurationHasNoName_usesArgumentsAsFallbackName() async throws {
        // Given
        try makeSubject(
            command: UnnamedCommand(),
            commandArguments: ["mystery"]
        )
        let alertController = AlertController()

        // When
        try await AlertController.$current.withValue(alertController) {
            try await subject.run(
                fullHandle: "tuist/tuist",
                serverURL: .test(),
                shouldTrackAnalytics: true
            )
        }

        // Then
        verify(uploadAnalyticsService)
            .upload(
                commandEvent: .matching { event in
                    event.name == "mystery" && event.subcommand == nil
                },
                fullHandle: .any,
                serverURL: .any,
                sessionDirectory: .any
            )
            .called(1)
        XCTAssertEqual(alertController.warnings().count, 1)
        XCTAssertEqual(
            alertController.warnings().first?.message.plain(),
            "Failed to resolve canonical command metadata for analytics. Falling back to command arguments."
        )
    }

    func test_whenDefaultSubcommandIsNamedRun_uploadsItsParentCommand() async throws {
        // Given
        try makeSubject(
            command: GenerateLikeRunCommand(),
            commandArguments: ["generate", "--no-open", "--configuration", "Release"]
        )

        // When
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true
        )

        // Then
        verify(uploadAnalyticsService)
            .upload(
                commandEvent: .matching { event in
                    event.name == "generate" &&
                        event.subcommand == "run" &&
                        event.commandArguments == ["generate", "--no-open", "--configuration", "Release"]
                },
                fullHandle: .any,
                serverURL: .any,
                sessionDirectory: .any
            )
            .called(1)
    }

    func test_whenTopLevelRunCommand_uploadsOnlyItsName() async throws {
        // Given
        try makeSubject(
            command: GenerateLikeRunCommand(),
            commandArguments: ["run", "https://tuist.dev/tuist/tuist/previews/1", "--", "--token", "secret"]
        )

        // When
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true
        )

        // Then
        verify(uploadAnalyticsService)
            .upload(
                commandEvent: .matching { event in
                    event.name == "run" && event.subcommand == nil && event.commandArguments == ["run"]
                },
                fullHandle: .any,
                serverURL: .any,
                sessionDirectory: .any
            )
            .called(1)
    }

    func test_whenArgumentsCarrySecrets_doesNotUploadThem() async throws {
        let commands = [
            ["auth", "login", "--email", "a@tuist.dev", "--password", "S3CRET one"],
            ["sandbox", "exec", "id", "--env", "NPM_TOKEN=S3CRET", "--", "curl", "-H", "S3CRET"],
            ["xcodebuild", "build", "-scheme", "App", "API_KEY=S3CRET"],
        ]
        for arguments in commands {
            // Given
            let uploads = MockUploadAnalyticsServicing()
            let uploaded = ThreadSafe<[TuistCore.CommandEvent]>([])
            given(uploads)
                .upload(commandEvent: .any, fullHandle: .any, serverURL: .any, sessionDirectory: .any)
                .willProduce { event, _, _, _ in
                    uploaded.mutate { $0.append(event) }
                    return .test()
                }
            try makeSubject(
                command: FailingProcessCommand(arguments: arguments),
                commandArguments: arguments,
                uploadAnalyticsService: uploads
            )

            // When
            try? await subject.run(fullHandle: "tuist/tuist", serverURL: .test(), shouldTrackAnalytics: true)

            // Then
            let event = try XCTUnwrap(uploaded.value.first)
            XCTAssertEqual(event.commandArguments.first, arguments.first)
            XCTAssertFalse(
                "\(event.commandArguments) \(event.status)".contains("S3CRET"),
                "\(event.commandArguments) \(event.status)"
            )
        }
    }

    func test_whenCommandStoresResolvedAnalyticsMetadata_uploadsCanonicalValues() async throws {
        // Given
        try makeSubject(
            command: ResolvedMetadataCommand(),
            commandArguments: ["xcodebuild", "-workspace", "App.xcworkspace", "build"]
        )

        // When
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true
        )

        // Then
        verify(uploadAnalyticsService)
            .upload(
                commandEvent: .matching { event in
                    event.name == "xcodebuild" &&
                        event.subcommand == "build" &&
                        event.commandArguments == ["xcodebuild", "build", "-workspace", "App.xcworkspace"]
                },
                fullHandle: .any,
                serverURL: .any,
                sessionDirectory: .any
            )
            .called(1)
    }

    func test_whenOptionalAuthenticationIsEnabled_background_upload_does_not_add_a_flag() async throws {
        // Given
        try makeSubject(analyticsRequired: false)

        // When
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true,
            optionalAuthentication: true
        )

        // Then
        verify(backgroundProcessRunner)
            .runInBackground(
                .matching { arguments in
                    !arguments.contains("--optional-authentication")
                },
                environment: .any
            )
            .called(1)
    }

    func test_whenForegroundUpload_writesGitHubActionsJobSummary() async throws {
        // Given
        try makeSubject(analyticsRequired: true)

        // When
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true
        )

        // Then
        verify(gitHubActionsJobSummaryService)
            .writeJobSummary(testRunReports: .any, buildRunReports: .any, runURL: .any)
            .called(1)
    }

    func test_whenRunReportPathIsPassed_writesRunReport() async throws {
        // Given
        try makeSubject(analyticsRequired: true, runReportPath: "run-report.json")

        // When
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true
        )

        // Then
        verify(runReportService)
            .writeRunReport(.any, to: .value("run-report.json"))
            .called(1)
    }

    func test_whenNoRunReportPathIsPassed_doesNotTouchAnyRunReport() async throws {
        // Given
        try makeSubject(analyticsRequired: true)

        // When
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true
        )

        // Then
        verify(runReportService)
            .clearRunReport(at: .any)
            .called(0)
        verify(runReportService)
            .writeRunReport(.any, to: .any)
            .called(0)
    }

    /// The report is only written once the run URL is known, so an upload that fails leaves
    /// whatever was at the path before. Clearing it up front is what stops a downstream step from
    /// publishing a previous run's URL as if it were this one's.
    func test_whenUploadFails_clearsTheRunReportAndDoesNotWriteAStaleOne() async throws {
        // Given
        let uploadAnalyticsService = MockUploadAnalyticsServicing()
        given(uploadAnalyticsService)
            .upload(commandEvent: .any, fullHandle: .any, serverURL: .any, sessionDirectory: .any)
            .willThrow(TestCommand.TestError.commandFailed)
        try makeSubject(
            analyticsRequired: true,
            uploadAnalyticsService: uploadAnalyticsService,
            runReportPath: "run-report.json"
        )

        // When
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true
        )

        // Then
        verify(runReportService)
            .clearRunReport(at: .value("run-report.json"))
            .called(1)
        verify(runReportService)
            .writeRunReport(.any, to: .any)
            .called(0)
    }

    /// A failing command still produces a run worth linking to, so the report is written — but the
    /// path is cleared first, so a crash between the two can't leave a previous run's report.
    func test_whenCommandFails_clearsTheRunReportBeforeRunning() async throws {
        // Given
        try makeSubject(shouldFail: true, analyticsRequired: true, runReportPath: "run-report.json")

        // When
        await XCTAssertThrowsSpecific(
            try await subject.run(
                fullHandle: "tuist/tuist",
                serverURL: .test(),
                shouldTrackAnalytics: true
            ),
            TestCommand.TestError.commandFailed
        )

        // Then
        verify(runReportService)
            .clearRunReport(at: .value("run-report.json"))
            .called(1)
        verify(runReportService)
            .writeRunReport(.any, to: .any)
            .called(1)
    }

    func test_whenBestEffortForegroundUploadTimesOut_doesNotWriteGitHubActionsJobSummary() async throws {
        // Given
        try await withMockedEnvironment {
            Environment.mocked?.variables["CI"] = "true"
            let delayedUploadAnalyticsService = DelayedUploadAnalyticsService(delay: .seconds(1))
            try makeSubject(
                analyticsRequired: false,
                uploadAnalyticsService: delayedUploadAnalyticsService,
                bestEffortForegroundUploadTimeout: .milliseconds(1)
            )

            // When
            try await subject.run(
                fullHandle: "tuist/tuist",
                serverURL: .test(),
                shouldTrackAnalytics: true
            )

            // Then
            verify(gitHubActionsJobSummaryService)
                .writeJobSummary(testRunReports: .any, buildRunReports: .any, runURL: .any)
                .called(0)
        }
    }

    func test_whenBackgroundUpload_doesNotWriteGitHubActionsJobSummary() async throws {
        // Given
        try makeSubject(analyticsRequired: false)

        // When
        try await subject.run(
            fullHandle: "tuist/tuist",
            serverURL: .test(),
            shouldTrackAnalytics: true
        )

        // Then
        verify(gitHubActionsJobSummaryService)
            .writeJobSummary(testRunReports: .any, buildRunReports: .any, runURL: .any)
            .called(0)
    }
}

private struct DelayedUploadAnalyticsService: UploadAnalyticsServicing {
    let delay: Duration

    @discardableResult
    func upload(
        commandEvent _: TuistCore.CommandEvent,
        fullHandle _: String,
        serverURL _: URL,
        sessionDirectory _: AbsolutePath?
    ) async throws -> ServerCommandEvent {
        try await Task.sleep(for: delay)
        return .test()
    }
}

private actor AuthenticationConfigRecorder {
    private var recordedValues: [Bool] = []

    func record(_ value: Bool) {
        recordedValues.append(value)
    }

    func values() -> [Bool] {
        recordedValues
    }
}

private enum ConfigObservingCommandState {
    static var recorder = AuthenticationConfigRecorder()
    static var analyticsRequired = false
}

private struct TestCommand: TrackableParsableCommand, ParsableCommand, RunReportingCommand {
    enum TestError: FatalError, Equatable {
        case commandFailed

        var type: ErrorType {
            switch self {
            case .commandFailed:
                return .abort
            }
        }

        var description: String {
            "Command failed"
        }
    }

    static var configuration: CommandConfiguration {
        CommandConfiguration(commandName: "test")
    }

    var flag: Bool = false
    var shouldFail: Bool = false
    var analyticsRequired: Bool = false
    var runReportPath: String?

    func run() throws {
        if shouldFail {
            throw TestError.commandFailed
        }
    }
}

private struct ConfigObservingCommand: TrackableParsableCommand, AsyncParsableCommand {
    static var configuration: CommandConfiguration {
        CommandConfiguration(commandName: "observe")
    }

    var analyticsRequired: Bool {
        ConfigObservingCommandState.analyticsRequired
    }

    func run() async throws {
        await ConfigObservingCommandState.recorder.record(ServerAuthenticationConfig.current.optionalAuthentication)
    }
}

private struct UnnamedCommand: TrackableParsableCommand, ParsableCommand {
    static var configuration: CommandConfiguration {
        CommandConfiguration()
    }

    var analyticsRequired: Bool { true }

    func run() throws {}
}

private struct GenerateLikeRunCommand: TrackableParsableCommand, ParsableCommand {
    static var configuration: CommandConfiguration {
        CommandConfiguration(commandName: "run", _superCommandName: "generate")
    }

    var analyticsRequired: Bool { true }

    func run() throws {}
}

private struct ResolvedMetadataCommand: TrackableParsableCommand, AsyncParsableCommand {
    static var configuration: CommandConfiguration {
        CommandConfiguration()
    }

    var analyticsRequired: Bool { true }

    func run() async throws {
        await RunMetadataStorage.current.update(
            resolvedCommandMetadata: AnalyticsCommandMetadata(
                name: "xcodebuild",
                subcommand: "build",
                commandArguments: ["xcodebuild", "build", "-workspace", "App.xcworkspace"]
            )
        )
    }
}

private struct FailingProcessCommand: TrackableParsableCommand, AsyncParsableCommand {
    static var configuration: CommandConfiguration {
        CommandConfiguration(commandName: "failing")
    }

    var analyticsRequired: Bool { true }
    var arguments: [String] = []

    enum CodingKeys: CodingKey {}

    init() {}

    init(arguments: [String]) {
        self.arguments = arguments
    }

    func run() async throws {
        throw CommandError.terminated(65, stderr: "", command: ["/usr/bin/xcrun"] + arguments)
    }
}
