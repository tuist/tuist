import Foundation
import Mockable
import Testing
import TuistConfigLoader
import TuistConstants
import TuistEnvironment
import TuistEnvironmentTesting
import TuistNooraTesting
import TuistOpener
import TuistServer

@testable import TuistOrganizationCommand

struct OrganizationBillingServiceTests {
    private let serverEnvironmentService = MockServerEnvironmentServicing()
    private let opener = MockOpening()
    private let configLoader = MockConfigLoading()
    private let subject: OrganizationBillingService

    init() {
        subject = OrganizationBillingService(
            serverEnvironmentService: serverEnvironmentService,
            opener: opener,
            configLoader: configLoader
        )

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test())
        given(serverEnvironmentService)
            .url(configServerURL: .any)
            .willReturn(Constants.URLs.production)
    }

    @Test(.withMockedEnvironment()) func run_opens_browser_when_interactive() async throws {
        let environment = try #require(Environment.mocked)
        environment.isStandardOutputInteractive = true
        let expectedURL = Constants.URLs.production
            .appendingPathComponent("tuist")
            .appendingPathComponent("billing")
        given(opener).open(url: .value(expectedURL)).willReturn()

        try await subject.run(organizationName: "tuist", json: false, directory: nil)

        verify(opener).open(url: .value(expectedURL)).called(1)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora) func run_prints_url_when_non_interactive() async throws {
        let environment = try #require(Environment.mocked)
        environment.isStandardOutputInteractive = false

        try await subject.run(organizationName: "tuist", json: false, directory: nil)

        verify(opener).open(url: .any).called(0)
        #expect(logOutput().contains("https://tuist.dev/tuist/billing"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora) func run_outputs_json_without_opening_browser() async throws {
        let environment = try #require(Environment.mocked)
        environment.isStandardOutputInteractive = true

        try await subject.run(organizationName: "tuist", json: true, directory: nil)

        verify(opener).open(url: .any).called(0)
        let output = logOutput()
        #expect(output.contains("\"url\""))
        #expect(output.contains("https://tuist.dev/tuist/billing"))
    }
}
