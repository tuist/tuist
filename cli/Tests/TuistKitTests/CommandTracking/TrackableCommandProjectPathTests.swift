import ArgumentParser
import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import Testing
import TuistConfigLoader
import TuistCore
import TuistEnvironment
import TuistEnvironmentTesting
import TuistGit
import TuistJobSummary
import TuistProcess
import TuistServer
import TuistSupport

import TestCoverageAttribution
@testable import TuistKit
@testable import TuistTesting

@Suite(.coverageAttribution)
struct TrackableCommandProjectPathTests {
    @Test(.withMockedEnvironment(), .inTemporaryDirectory, arguments: [false, true], [false, true])
    func analytics_uses_the_parsed_project_path_even_when_raw_arguments_disagree(
        shouldFail: Bool,
        analyticsRequired: Bool
    ) async throws {
        let sessionDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = sessionDirectory.appending(component: "app")
        let gitController = MockGitControlling()
        let uploadAnalyticsService = MockUploadAnalyticsServicing()
        let jobSummaryService = MockGitHubActionsJobSummaryServicing()
        let backgroundProcessRunner = MockBackgroundProcessRunning()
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
        given(jobSummaryService)
            .writeJobSummary(testRunReports: .any, buildRunReports: .any, runURL: .any)
            .willReturn()
        let subject = TrackableCommand(
            command: ProjectCommand(path: projectPath.pathString, shouldFail: shouldFail, analyticsRequired: analyticsRequired),
            commandArguments: ["generate", "--path", "/wrong-directory"],
            commandEventFactory: CommandEventFactory(gitController: gitController),
            backgroundProcessRunner: backgroundProcessRunner,
            uploadAnalyticsService: uploadAnalyticsService,
            gitHubActionsJobSummaryService: jobSummaryService,
            sessionDirectory: sessionDirectory
        )

        do {
            try await subject.run(fullHandle: "tuist/app", serverURL: .test(), shouldTrackAnalytics: true)
            #expect(!shouldFail)
        } catch {
            #expect(shouldFail)
            #expect(error is ProjectCommand.Failure)
        }

        verify(gitController)
            .gitInfo(workingDirectory: .value(projectPath))
            .called(analyticsRequired ? 1 : 0)
        verify(uploadAnalyticsService)
            .upload(commandEvent: .any, fullHandle: .value("tuist/app"), serverURL: .any, sessionDirectory: .any)
            .called(analyticsRequired ? 1 : 0)
        verify(backgroundProcessRunner)
            .runInBackground(
                .matching { arguments in
                    guard let command = try? AnalyticsUploadCommand.parse(Array(arguments.dropFirst(2))) else { return false }
                    return command.projectPath == projectPath.pathString && command.sessionDirectory == sessionDirectory
                        .pathString && command.prepareEvent
                },
                environment: .any
            )
            .called(analyticsRequired ? 0 : 1)
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedSwiftVersionProvider,
        .inTemporaryDirectory,
        arguments: [false, true],
        [false, true]
    )
    func cache_setup_on_ci_preserves_analytics_without_waiting_for_best_effort_uploads(
        analyticsRequired: Bool,
        shouldFail: Bool
    ) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let queuedEvent = directory.appending(component: "queued-event.json")
        let reportPath = directory.appending(component: "report.json")
        Environment.mocked?.variables["CI"] = "true"
        let swiftVersionProvider = try #require(SwiftVersionProvider.mocked)
        if analyticsRequired {
            given(swiftVersionProvider).swiftVersion().willReturn("6.4")
        } else {
            given(swiftVersionProvider).swiftVersion().willThrow(SwiftVersionProviderError.parseSwiftVersion("unavailable"))
        }
        let gitController = MockGitControlling()
        given(gitController).gitInfo(workingDirectory: .any).willReturn(.test())
        let backgroundProcessRunner = MockBackgroundProcessRunning()
        given(backgroundProcessRunner)
            .runInBackground(.any, environment: .any)
            .willProduce { arguments, _ in
                try FileManager.default.moveItem(atPath: arguments[2], toPath: queuedEvent.pathString)
            }
        let uploadAnalyticsService = MockUploadAnalyticsServicing()
        given(uploadAnalyticsService)
            .upload(commandEvent: .any, fullHandle: .any, serverURL: .any, sessionDirectory: .any)
            .willReturn(.test())
        let jobSummaryService = MockGitHubActionsJobSummaryServicing()
        given(jobSummaryService)
            .writeJobSummary(testRunReports: .any, buildRunReports: .any, runURL: .any)
            .willReturn()
        let authenticationController = MockServerAuthenticationControlling()
        given(authenticationController).authenticationToken(serverURL: .any, refreshIfNeeded: .any).willReturn(nil)
        let subject = TrackableCommand(
            command: CacheSetupCommand(
                analyticsRequired: analyticsRequired, runReportPath: reportPath.pathString, shouldFail: shouldFail
            ),
            commandArguments: ["setup", "cache"],
            commandEventFactory: CommandEventFactory(gitController: gitController),
            backgroundProcessRunner: backgroundProcessRunner,
            uploadAnalyticsService: uploadAnalyticsService,
            serverAuthenticationController: authenticationController,
            gitHubActionsJobSummaryService: jobSummaryService,
            sessionDirectory: directory
        )

        do {
            try await subject.run(
                fullHandle: "tuist/app", serverURL: .test(), shouldTrackAnalytics: true,
                optionalAuthentication: !analyticsRequired
            )
            #expect(!shouldFail)
        } catch {
            #expect(shouldFail)
            #expect(error is ProjectCommand.Failure)
        }

        #expect(try await FileSystem().exists(reportPath) == analyticsRequired)
        #expect(try await FileSystem().exists(queuedEvent) == !analyticsRequired)
        if !analyticsRequired {
            let info: TrackableCommandInfo = try await FileSystem().readJSONFile(at: queuedEvent)
            swiftVersionProvider.reset()
            given(swiftVersionProvider).swiftVersion().willReturn("6.4")
            let configLoader = MockConfigLoading()
            given(configLoader).loadConfig(path: .any).willReturn(.default)
            let worker = AnalyticsUploadCommandService(
                uploadAnalyticsService: uploadAnalyticsService,
                configLoader: configLoader,
                commandEventFactory: CommandEventFactory(gitController: gitController)
            )
            try await worker.run(
                eventFilePath: queuedEvent.pathString,
                fullHandle: "tuist/app",
                serverURL: "https://tuist.dev",
                sessionDirectory: directory.pathString,
                projectPath: directory.pathString,
                prepareEvent: true
            )
            verify(uploadAnalyticsService)
                .upload(
                    commandEvent: .matching {
                        $0.runId == info.runId && $0.ranAt == info.ranAt && $0.durationInMs == info.durationInMs
                            && $0.name == "setup" && $0.subcommand == "cache"
                            && $0.status == (shouldFail ? .failure("failed") : .success) && $0.swiftVersion == "6.4"
                    },
                    fullHandle: .value("tuist/app"),
                    serverURL: .any,
                    sessionDirectory: .value(directory)
                )
                .called(1)
            #expect(try await FileSystem().exists(queuedEvent) == false)
        }
    }
}

private struct CacheSetupCommand: ParsableCommand, TrackableParsableCommand, RunReportingCommand {
    static var configuration: CommandConfiguration {
        CommandConfiguration(commandName: "cache", _superCommandName: "setup")
    }

    var analyticsRequired: Bool = false
    var runReportPath: String?
    var shouldFail: Bool = false

    func run() throws {
        if shouldFail { throw ProjectCommand.Failure.failed }
    }
}

private struct ProjectCommand: ParsableCommand, ProjectPathProviding, TrackableParsableCommand {
    enum Failure: Error {
        case failed
    }

    static var configuration: CommandConfiguration {
        CommandConfiguration(commandName: "generate")
    }

    var path: String?
    var shouldFail: Bool = false
    var analyticsRequired: Bool = true

    func run() throws {
        if shouldFail { throw Failure.failed }
    }
}
