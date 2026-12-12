import Foundation
import Mockable
import Testing
import TuistConfigLoader
import TuistConstants
import TuistEnvironment
import TuistEnvironmentTesting
import TuistNooraTesting
import TuistServer

@testable import TuistProjectCommand

struct ProjectCreateServiceTests {
    private let createProjectService = MockCreateProjectServicing()
    private let serverEnvironmentService = MockServerEnvironmentServicing()
    private let configLoader = MockConfigLoading()
    private let subject: ProjectCreateService

    init() {
        subject = ProjectCreateService(
            createProjectService: createProjectService,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader
        )

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test())
        given(serverEnvironmentService)
            .url(configServerURL: .any)
            .willReturn(Constants.URLs.production)
    }

    @Test(.withMockedEnvironment()) func run_throws_when_build_system_missing_in_non_interactive_mode() async throws {
        let environment = try #require(Environment.mocked)
        environment.isStandardOutputInteractive = false

        await #expect(throws: ProjectCreateServiceError.missingBuildSystem) {
            try await subject.run(
                fullHandle: "tuist/app",
                directory: nil,
                buildSystem: nil,
                json: false
            )
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora) func run_with_json_outputs_created_project() async throws {
        given(createProjectService)
            .createProject(
                fullHandle: .value("tuist/app"),
                buildSystem: .value(.xcode),
                serverURL: .any
            )
            .willReturn(.test(fullName: "tuist/app", defaultBranch: "main"))

        try await subject.run(
            fullHandle: "tuist/app",
            directory: nil,
            buildSystem: .xcode,
            json: true
        )

        let output = logOutput()
        #expect(output.contains("tuist/app"))
        #expect(output.contains("main"))
    }
}
