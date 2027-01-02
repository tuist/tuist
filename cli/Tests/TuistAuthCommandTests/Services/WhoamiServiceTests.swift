import Foundation
import Mockable
import TestCoverageAttribution
import Testing
import TuistConfigLoader
import TuistConstants
import TuistEnvironment
import TuistEnvironmentTesting
import TuistServer

@testable import TuistAuthCommand

@Suite(.coverageAttribution)
struct WhoamiServiceTests {
    private let serverAuthenticationController: MockServerAuthenticationControlling
    private let configLoader: MockConfigLoading
    private let serverEnvironmentService: MockServerEnvironmentServicing
    private let serverURL = URL(string: "https://test.tuist.dev")!

    init() {
        serverAuthenticationController = MockServerAuthenticationControlling()
        configLoader = MockConfigLoading()
        serverEnvironmentService = MockServerEnvironmentServicing()
        given(configLoader).loadConfig(path: .any).willReturn(.test(url: serverURL))
        given(serverEnvironmentService).url(configServerURL: .value(serverURL)).willReturn(serverURL)
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_in_as_user_with_username() async throws {
        var output: [String] = []
        let subject = WhoamiService(
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .value(serverURL))
            .willReturn(
                .user(
                    accessToken: .test(
                        email: "tuist@tuist.dev",
                        preferredUsername: "tuist"
                    ),
                    refreshToken: .test()
                )
            )

        try await subject.run(directory: nil, serverURL: nil)

        #expect(output == ["tuist"])
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_in_as_user_with_email_fallback() async throws {
        var output: [String] = []
        let subject = WhoamiService(
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .value(serverURL))
            .willReturn(
                .user(
                    accessToken: .test(
                        email: "tuist@tuist.dev",
                        preferredUsername: nil
                    ),
                    refreshToken: .test()
                )
            )

        try await subject.run(directory: nil, serverURL: nil)

        #expect(output == ["tuist@tuist.dev"])
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_in_as_user_without_identity() async throws {
        var output: [String] = []
        let subject = WhoamiService(
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .value(serverURL))
            .willReturn(
                .user(
                    accessToken: .test(
                        email: nil,
                        preferredUsername: nil
                    ),
                    refreshToken: .test()
                )
            )

        try await subject.run(directory: nil, serverURL: nil)

        #expect(output == ["Authenticated as user"])
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_in_json() async throws {
        var output: [String] = []
        let subject = WhoamiService(
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .value(serverURL))
            .willReturn(
                .user(
                    accessToken: .test(
                        email: "tuist@tuist.dev",
                        preferredUsername: "tuist"
                    ),
                    refreshToken: .test()
                )
            )

        try await subject.run(directory: nil, serverURL: nil, json: true)

        #expect(output.count == 1)
        let data = try #require(output.first?.data(using: .utf8))
        let decoded = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(decoded == ["account": "tuist", "server_url": "https://test.tuist.dev"])
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_in_with_account_token() async throws {
        var output: [String] = []
        let subject = WhoamiService(
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .value(serverURL))
            .willReturn(
                .account(
                    .test(
                        email: "account@tuist.dev",
                        preferredUsername: "tuist-account"
                    )
                )
            )

        try await subject.run(directory: nil, serverURL: nil)

        #expect(output == ["tuist-account (account token)"])
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_in_with_account_token_without_identity() async throws {
        var output: [String] = []
        let subject = WhoamiService(
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .value(serverURL))
            .willReturn(
                .account(
                    .test(
                        email: nil,
                        preferredUsername: nil
                    )
                )
            )

        try await subject.run(directory: nil, serverURL: nil)

        #expect(output == ["Authenticated with an account token"])
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_in_with_project_token_from_tuist_token() async throws {
        let environment = try #require(Environment.mocked)
        environment.variables[Constants.EnvironmentVariables.token] = "project-token"
        var output: [String] = []
        let subject = WhoamiService(
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .value(serverURL))
            .willReturn(.project("project-token"))

        try await subject.run(directory: nil, serverURL: nil)

        #expect(output == ["Authenticated with a project token (TUIST_TOKEN)"])
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_in_with_project_token_from_deprecated_token() async throws {
        let environment = try #require(Environment.mocked)
        environment.variables[Constants.EnvironmentVariables.deprecatedToken] = "project-token"
        var output: [String] = []
        let subject = WhoamiService(
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .value(serverURL))
            .willReturn(.project("project-token"))

        try await subject.run(directory: nil, serverURL: nil)

        #expect(output == ["Authenticated with a project token (TUIST_CONFIG_TOKEN)"])
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_in_with_project_token_from_cloud_token() async throws {
        let environment = try #require(Environment.mocked)
        environment.variables["TUIST_CONFIG_CLOUD_TOKEN"] = "project-token"
        var output: [String] = []
        let subject = WhoamiService(
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .value(serverURL))
            .willReturn(.project("project-token"))

        try await subject.run(directory: nil, serverURL: nil)

        #expect(output == ["Authenticated with a project token (TUIST_CONFIG_CLOUD_TOKEN)"])
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_in_with_project_token_without_env_var() async throws {
        var output: [String] = []
        let subject = WhoamiService(
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .value(serverURL))
            .willReturn(.project("project-token"))

        try await subject.run(directory: nil, serverURL: nil)

        #expect(output == ["Authenticated with a project token"])
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_out() async throws {
        let subject = WhoamiService(
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { _ in }
        )
        given(serverAuthenticationController)
            .authenticationToken(serverURL: .value(serverURL))
            .willReturn(nil)

        await #expect(throws: ServerSessionControllerError.unauthenticated) {
            try await subject.run(directory: nil, serverURL: nil)
        }
    }
}
