import Foundation
import Mockable
import Testing
import TuistConfig
import TuistConfigLoader
import TuistEnvironment
import TuistEnvironmentTesting
import TuistNooraTesting
import TuistServer

import TestCoverageAttribution
@testable import TuistTestCommand

@Suite(.coverageAttribution)
struct TestCaseRunShowCommandServiceTests {
    private let getTestCaseRunService = MockGetTestCaseRunServicing()
    private let serverEnvironmentService = MockServerEnvironmentServicing()
    private let configLoader = MockConfigLoading()
    private let subject: TestCaseRunShowCommandService

    init() {
        subject = TestCaseRunShowCommandService(
            getTestCaseRunService: getTestCaseRunService,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader
        )
    }

    @Test(.withMockedEnvironment()) func run_when_full_handle_is_not_passed_and_absent_in_config() async throws {
        // Given
        let tuist = Tuist.test(fullHandle: nil)
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(nil)
        given(configLoader).loadConfig(path: .value(directoryPath)).willReturn(tuist)
        let serverURL = URL(string: "https://\(UUID().uuidString).tuist.dev")!
        given(serverEnvironmentService).url(configServerURL: .value(tuist.url)).willReturn(serverURL)

        // When/Then
        await #expect(throws: TestCaseRunShowCommandServiceError.missingFullHandle, performing: {
            try await subject.run(
                project: nil,
                testCaseRunId: "run-id",
                path: nil,
                json: false
            )
        })
    }

    @Test(
        .withMockedEnvironment(arguments: ["--json"]),
        .withMockedNoora
    ) func run_with_json_output() async throws {
        // Given
        let fullHandle = "\(UUID().uuidString)/\(UUID().uuidString)"
        let tuist = Tuist.test(fullHandle: fullHandle)
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(nil)
        given(configLoader).loadConfig(path: .value(directoryPath)).willReturn(tuist)
        let serverURL = URL(string: "https://\(UUID().uuidString).tuist.dev")!
        given(serverEnvironmentService).url(configServerURL: .value(tuist.url)).willReturn(serverURL)
        let testCaseRun = ServerTestCaseRun.test(
            moduleName: "AuthTests",
            name: "testLogin()"
        )
        given(getTestCaseRunService).getTestCaseRun(
            fullHandle: .value(fullHandle),
            testCaseRunId: .value("run-123"),
            serverURL: .value(serverURL)
        ).willReturn(testCaseRun)

        // When
        try await subject.run(
            project: nil,
            testCaseRunId: "run-123",
            path: nil,
            json: true
        )

        // Then
        #expect(ui().contains("testLogin()"))
        #expect(ui().contains("AuthTests"))
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedNoora
    ) func run_with_text_output() async throws {
        // Given
        let fullHandle = "\(UUID().uuidString)/\(UUID().uuidString)"
        let tuist = Tuist.test(fullHandle: fullHandle)
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(nil)
        given(configLoader).loadConfig(path: .value(directoryPath)).willReturn(tuist)
        let serverURL = URL(string: "https://\(UUID().uuidString).tuist.dev")!
        given(serverEnvironmentService).url(configServerURL: .value(tuist.url)).willReturn(serverURL)
        let testCaseRun = ServerTestCaseRun.test(
            duration: 2500,
            gitBranch: "feature/auth",
            gitCommitSha: "abc1234",
            isCi: true,
            isFlaky: true,
            moduleName: "AppTests",
            name: "testFlaky()",
            scheme: "App",
            status: .failure,
            suiteName: "FlakyTests"
        )
        given(getTestCaseRunService).getTestCaseRun(
            fullHandle: .value(fullHandle),
            testCaseRunId: .value("run-456"),
            serverURL: .value(serverURL)
        ).willReturn(testCaseRun)

        // When
        try await subject.run(
            project: nil,
            testCaseRunId: "run-456",
            path: nil,
            json: false
        )

        // Then
        #expect(ui().contains("AppTests/FlakyTests/testFlaky()"))
        #expect(ui().contains("Result"))
        #expect(ui().contains("failure"))
        #expect(ui().contains("2.50s"))
        #expect(ui().contains("Flaky:     Yes"))
        #expect(ui().contains("Context"))
        #expect(ui().contains("CI:        Yes"))
        #expect(ui().contains("feature/auth"))
        #expect(ui().contains("abc1234"))
        #expect(ui().contains("App"))
        #expect(ui().contains("IDs"))
        #expect(ui().contains("Test Run:  test-run-id"))
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedNoora
    ) func run_with_failures() async throws {
        // Given
        let fullHandle = "\(UUID().uuidString)/\(UUID().uuidString)"
        let tuist = Tuist.test(fullHandle: fullHandle)
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(nil)
        given(configLoader).loadConfig(path: .value(directoryPath)).willReturn(tuist)
        let serverURL = URL(string: "https://\(UUID().uuidString).tuist.dev")!
        given(serverEnvironmentService).url(configServerURL: .value(tuist.url)).willReturn(serverURL)
        let testCaseRun = ServerTestCaseRun.test(
            failures: [
                .init(
                    issue_type: "assertionFailure",
                    line_number: 42,
                    message: "Expected true but got false",
                    path: "Tests/AppTests/LoginTests.swift"
                ),
            ],
            status: .failure
        )
        given(getTestCaseRunService).getTestCaseRun(
            fullHandle: .value(fullHandle),
            testCaseRunId: .value("run-fail"),
            serverURL: .value(serverURL)
        ).willReturn(testCaseRun)

        // When
        try await subject.run(
            project: nil,
            testCaseRunId: "run-fail",
            path: nil,
            json: false
        )

        // Then
        #expect(ui().contains("Failures"))
        #expect(ui().contains("assertionFailure"))
        #expect(ui().contains("Tests/AppTests/LoginTests.swift:42"))
        #expect(ui().contains("Expected true but got false"))
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedNoora
    ) func run_with_repetitions() async throws {
        // Given
        let fullHandle = "\(UUID().uuidString)/\(UUID().uuidString)"
        let tuist = Tuist.test(fullHandle: fullHandle)
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(nil)
        given(configLoader).loadConfig(path: .value(directoryPath)).willReturn(tuist)
        let serverURL = URL(string: "https://\(UUID().uuidString).tuist.dev")!
        given(serverEnvironmentService).url(configServerURL: .value(tuist.url)).willReturn(serverURL)
        let testCaseRun = ServerTestCaseRun.test(
            isFlaky: true,
            repetitions: [
                .init(duration: 500, repetition_number: 1, status: .failure),
                .init(duration: 600, repetition_number: 2, status: .success),
            ]
        )
        given(getTestCaseRunService).getTestCaseRun(
            fullHandle: .value(fullHandle),
            testCaseRunId: .value("run-rep"),
            serverURL: .value(serverURL)
        ).willReturn(testCaseRun)

        // When
        try await subject.run(
            project: nil,
            testCaseRunId: "run-rep",
            path: nil,
            json: false
        )

        // Then
        #expect(ui().contains("Repetitions"))
        #expect(ui().contains("#1: failure"))
        #expect(ui().contains("#2: success"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora) func run_with_explicit_project_handle() async throws {
        // Given
        let configFullHandle = "\(UUID().uuidString)/\(UUID().uuidString)"
        let explicitFullHandle = "\(UUID().uuidString)/\(UUID().uuidString)"
        let tuist = Tuist.test(fullHandle: configFullHandle)
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(nil)
        given(configLoader).loadConfig(path: .value(directoryPath)).willReturn(tuist)
        let serverURL = URL(string: "https://\(UUID().uuidString).tuist.dev")!
        given(serverEnvironmentService).url(configServerURL: .value(tuist.url)).willReturn(serverURL)
        let testCaseRun = ServerTestCaseRun.test()
        given(getTestCaseRunService).getTestCaseRun(
            fullHandle: .value(explicitFullHandle),
            testCaseRunId: .value("run-123"),
            serverURL: .value(serverURL)
        ).willReturn(testCaseRun)

        // When
        try await subject.run(
            project: explicitFullHandle,
            testCaseRunId: "run-123",
            path: nil,
            json: false
        )

        // Then
        verify(getTestCaseRunService).getTestCaseRun(
            fullHandle: .value(explicitFullHandle),
            testCaseRunId: .any,
            serverURL: .any
        ).called(1)
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedNoora
    ) func run_with_crash_report() async throws {
        // Given
        let fullHandle = "\(UUID().uuidString)/\(UUID().uuidString)"
        let tuist = Tuist.test(fullHandle: fullHandle)
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(nil)
        given(configLoader).loadConfig(path: .value(directoryPath)).willReturn(tuist)
        let serverURL = URL(string: "https://\(UUID().uuidString).tuist.dev")!
        given(serverEnvironmentService).url(configServerURL: .value(tuist.url)).willReturn(serverURL)
        let testCaseRun = ServerTestCaseRun.test(
            id: "run-crash",
            crashReport: .init(
                attachment_url: "https://cloud.tuist.dev/api/projects/tuist/tuist/tests/test-case-runs/run-crash/attachments/MyApp-2024-01-15-123456.ips",
                exception_subtype: "KERN_INVALID_ADDRESS",
                exception_type: "EXC_CRASH",
                signal: "SIGABRT",
                triggered_thread_frames: "0  libswiftCore.dylib  _assertionFailure + 156\n1  MyApp               MyApp.example() + 180"
            ),
            status: .failure
        )
        given(getTestCaseRunService).getTestCaseRun(
            fullHandle: .value(fullHandle),
            testCaseRunId: .value("run-crash"),
            serverURL: .value(serverURL)
        ).willReturn(testCaseRun)

        // When
        try await subject.run(
            project: nil,
            testCaseRunId: "run-crash",
            path: nil,
            json: false
        )

        // Then
        #expect(ui().contains("Crash Report"))
        #expect(ui().contains("EXC_CRASH"))
        #expect(ui().contains("SIGABRT"))
        #expect(ui().contains("KERN_INVALID_ADDRESS"))
        #expect(ui().contains("_assertionFailure + 156"))
        #expect(ui().contains("Full crash report"))
        #expect(ui().contains("test-case-runs/run-crash/attachments/MyApp-2024-01-15-123456.ips"))
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedNoora
    ) func run_with_attachments() async throws {
        // Given
        let fullHandle = "\(UUID().uuidString)/\(UUID().uuidString)"
        let tuist = Tuist.test(fullHandle: fullHandle)
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(nil)
        given(configLoader).loadConfig(path: .value(directoryPath)).willReturn(tuist)
        let serverURL = URL(string: "https://\(UUID().uuidString).tuist.dev")!
        given(serverEnvironmentService).url(configServerURL: .value(tuist.url)).willReturn(serverURL)
        let testCaseRun = ServerTestCaseRun.test(
            attachments: [
                .init(
                    file_name: "screenshot.png",
                    url: "https://cloud.tuist.dev/tuist/tuist/tests/test-cases/runs/run-id/attachments/screenshot.png"
                ),
                .init(
                    file_name: "debug.log",
                    url: "https://cloud.tuist.dev/tuist/tuist/tests/test-cases/runs/run-id/attachments/debug.log"
                ),
            ]
        )
        given(getTestCaseRunService).getTestCaseRun(
            fullHandle: .value(fullHandle),
            testCaseRunId: .value("run-attach"),
            serverURL: .value(serverURL)
        ).willReturn(testCaseRun)

        // When
        try await subject.run(
            project: nil,
            testCaseRunId: "run-attach",
            path: nil,
            json: false
        )

        // Then
        #expect(ui().contains("Attachments (2)"))
        #expect(ui().contains("screenshot.png"))
        #expect(ui().contains("debug.log"))
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedNoora
    ) func run_without_suite() async throws {
        // Given
        let fullHandle = "\(UUID().uuidString)/\(UUID().uuidString)"
        let tuist = Tuist.test(fullHandle: fullHandle)
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(nil)
        given(configLoader).loadConfig(path: .value(directoryPath)).willReturn(tuist)
        let serverURL = URL(string: "https://\(UUID().uuidString).tuist.dev")!
        given(serverEnvironmentService).url(configServerURL: .value(tuist.url)).willReturn(serverURL)
        let testCaseRun = ServerTestCaseRun.test(
            moduleName: "CoreTests",
            name: "testNoSuite()",
            suiteName: nil
        )
        given(getTestCaseRunService).getTestCaseRun(
            fullHandle: .value(fullHandle),
            testCaseRunId: .value("run-no-suite"),
            serverURL: .value(serverURL)
        ).willReturn(testCaseRun)

        // When
        try await subject.run(
            project: nil,
            testCaseRunId: "run-no-suite",
            path: nil,
            json: false
        )

        // Then
        #expect(ui().contains("testNoSuite()"))
        #expect(ui().contains("CoreTests"))
        #expect(!ui().contains("Suite:"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora) func run_shows_why_selective_testing_kept_the_test() async throws {
        // Given
        let fullHandle = "\(UUID().uuidString)/\(UUID().uuidString)"
        let tuist = Tuist.test(fullHandle: fullHandle)
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(nil)
        given(configLoader).loadConfig(path: .value(directoryPath)).willReturn(tuist)
        let serverURL = URL(string: "https://\(UUID().uuidString).tuist.dev")!
        given(serverEnvironmentService).url(configServerURL: .value(tuist.url)).willReturn(serverURL)
        let run = ServerTestCaseRun.test(
            selectiveTesting: .init(decision: .selected, matched_path: "Sources/App.swift", reason: "impacted", shard_index: 1)
        )
        given(getTestCaseRunService).getTestCaseRun(fullHandle: .any, testCaseRunId: .value("run-id"), serverURL: .any)
            .willReturn(run)

        // When
        try await subject.run(project: nil, testCaseRunId: "run-id", path: nil, json: false)

        // Then
        #expect(ui().contains("Selective Testing"))
        #expect(ui().contains("Decision:  selected"))
        #expect(ui().contains("Reason:    impacted"))
        #expect(ui().contains("Matched:   Sources/App.swift"))
        #expect(ui().contains("Shard:     1"))
    }
}
