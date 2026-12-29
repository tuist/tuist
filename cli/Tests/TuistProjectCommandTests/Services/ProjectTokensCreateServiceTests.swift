import Foundation
import Mockable
import Testing
import TuistConfigLoader
import TuistNooraTesting
import TuistServer

@testable import TuistProjectCommand

struct ProjectTokensCreateServiceTests {
    private let createProjectTokenService = MockCreateProjectTokenServicing()
    private let serverEnvironmentService = MockServerEnvironmentServicing()
    private let configLoader = MockConfigLoading()
    private let serverURL = URL(string: "https://test.tuist.dev")!

    init() {
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(url: serverURL))
        given(serverEnvironmentService)
            .url(configServerURL: .value(serverURL))
            .willReturn(serverURL)
    }

    @Test(.withMockedNoora) func prints_the_token_without_logging_it() async throws {
        // Given
        given(createProjectTokenService)
            .createProjectToken(
                fullHandle: .value("tuist-org/tuist"),
                serverURL: .any
            )
            .willReturn("new-token")
        var output: [String] = []
        let subject = ProjectTokensCreateService(
            createProjectTokenService: createProjectTokenService,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )

        // When
        try await subject.run(fullHandle: "tuist-org/tuist", directory: nil)

        // Then
        #expect(output == ["new-token"])
        #expect(!logOutput().contains("new-token"))
    }
}
