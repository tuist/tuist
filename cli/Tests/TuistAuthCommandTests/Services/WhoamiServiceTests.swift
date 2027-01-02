import Foundation
import Mockable
import TestCoverageAttribution
import Testing
import TuistConfigLoader
import TuistEnvironmentTesting
import TuistServer

@testable import TuistAuthCommand

@Suite(.coverageAttribution)
struct WhoamiServiceTests {
    private let serverSessionController: MockServerSessionControlling
    private let configLoader: MockConfigLoading
    private let serverEnvironmentService: MockServerEnvironmentServicing
    private let serverURL = URL(string: "https://test.tuist.dev")!

    init() {
        serverSessionController = MockServerSessionControlling()
        configLoader = MockConfigLoading()
        serverEnvironmentService = MockServerEnvironmentServicing()
        given(configLoader).loadConfig(path: .any).willReturn(.test(url: serverURL))
        given(serverEnvironmentService).url(configServerURL: .value(serverURL)).willReturn(serverURL)
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_in() async throws {
        var output: [String] = []
        let subject = WhoamiService(
            serverSessionController: serverSessionController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverSessionController)
            .authenticatedHandle(serverURL: .value(serverURL))
            .willReturn("tuist@tuist.dev")

        try await subject.run(directory: nil, serverURL: nil)

        #expect(output == ["tuist@tuist.dev"])
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_in_json() async throws {
        var output: [String] = []
        let subject = WhoamiService(
            serverSessionController: serverSessionController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverSessionController)
            .authenticatedHandle(serverURL: .value(serverURL))
            .willReturn("tuist")

        try await subject.run(directory: nil, serverURL: nil, json: true)

        #expect(output.count == 1)
        let data = try #require(output.first?.data(using: .utf8))
        let decoded = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(decoded == ["account": "tuist", "server_url": "https://test.tuist.dev"])
    }

    @Test(.withMockedEnvironment())
    func whoamiWithoutDefaultAccount() async throws {
        var output: [String] = []
        let subject = WhoamiService(
            serverSessionController: serverSessionController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { output.append($0) }
        )
        given(serverSessionController).authenticatedHandle(serverURL: .value(serverURL))
            .willThrow(ServerSessionControllerError.noDefaultAccount)

        await #expect(throws: ServerSessionControllerError.noDefaultAccount) {
            try await subject.run(directory: nil, serverURL: nil)
        }
        #expect(output.isEmpty)
        try await subject.run(directory: nil, serverURL: nil, json: true)

        let data = try #require(output.first?.data(using: .utf8))
        let decoded = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(decoded["account"] is NSNull)
        #expect(decoded["server_url"] as? String == serverURL.absoluteString)
    }

    @Test(.withMockedEnvironment())
    func whoami_when_logged_out() async throws {
        let subject = WhoamiService(
            serverSessionController: serverSessionController,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader,
            write: { _ in }
        )
        given(serverSessionController)
            .authenticatedHandle(serverURL: .value(serverURL))
            .willThrow(ServerSessionControllerError.unauthenticated)

        await #expect(throws: ServerSessionControllerError.unauthenticated) {
            try await subject.run(directory: nil, serverURL: nil)
        }
    }
}
