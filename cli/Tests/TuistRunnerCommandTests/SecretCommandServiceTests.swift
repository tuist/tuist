import Foundation
import Mockable
import TestCoverageAttribution
import Testing
import TuistEnvironmentTesting
import TuistNooraTesting
import TuistServer
@testable import TuistRunnerCommand

@Suite(.coverageAttribution)
struct SecretCommandServiceTests {
    private let service = MockSecretsServicing()

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func setSendsTheValueToTheVaultWithoutPrintingIt() async throws {
        let subject = try await subject(value: "s3cret-value")
        given(service).putSecret(accountHandle: .any, serverURL: .any, vault: .any, name: .any, value: .any).willReturn()

        try await subject.set(name: "NPM_TOKEN", vault: "ios", account: nil, path: "/project")

        verify(service).putSecret(
            accountHandle: .value("resolved-account"),
            serverURL: .value(RunnerVolumeTestData.serverURL),
            vault: .value("ios"),
            name: .value("NPM_TOKEN"),
            value: .value("s3cret-value")
        ).called(1)
        #expect(!ui().contains("s3cret-value"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func setRefusesAnEmptyValue() async throws {
        let subject = try await subject(value: "")

        await #expect(throws: SecretCommandError.self) {
            try await subject.set(name: "NPM_TOKEN", vault: "ios", account: nil, path: "/project")
        }
        verify(service).putSecret(accountHandle: .any, serverURL: .any, vault: .any, name: .any, value: .any).called(0)
    }

    @Test
    func aConnectionNamesAProjectOrAllOfThem() throws {
        #expect(try SecretVaultConnectCommand.parse(["ios", "--project", "app"]).target.handle == "app")
        #expect(try SecretVaultConnectCommand.parse(["ios", "--all-projects"]).target.handle == "*")
        // Leaving the project out must not mean all of them.
        #expect(throws: (any Error).self) { try SecretVaultConnectCommand.parse(["ios"]) }
        #expect(throws: (any Error).self) {
            try SecretVaultConnectCommand.parse(["ios", "--project", "app", "--all-projects"])
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func listShowsWhatReceivesEachVault() async throws {
        let subject = try await subject(value: "")
        let vaults: [ServerVault] = try RunnerVolumeTestData.decode("""
        [{"name":"android","connections":{},"secrets":[]},
         {"name":"ios","connections":{"remote_builds":["app","site"],"later_feature":["x"]},"secrets":[
          {"name":"NPM_TOKEN","last_used_at":null,"updated_at":"2026-12-27T00:00:00Z"},
          {"name":"KEY","last_used_at":"2026-12-27T00:00:00Z","updated_at":"2026-12-27T00:00:00Z"}]},
         {"name":"shared","connections":{"remote_builds":["*"]},"secrets":[]}]
        """)
        given(service).listVaults(accountHandle: .any, serverURL: .any).willReturn(vaults)

        try await subject.list(account: nil, path: "/project")

        #expect(ui().contains("android  not connected"))
        #expect(ui().contains("ios  remote builds of app, site"))
        #expect(ui().contains("  NPM_TOKEN  updated"))
        #expect(ui().contains("  KEY        updated"))
        #expect(ui().contains("shared  remote builds of all projects"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func disconnectSaysWhatStillReceivesTheSecrets() async throws {
        let subject = try await subject(value: "")
        given(service).disconnectVault(accountHandle: .any, serverURL: .any, name: .any, project: .value("app"))
            .willReturn(["*"])
        given(service).disconnectVault(accountHandle: .any, serverURL: .any, name: .any, project: .value("*"))
            .willReturn([])

        try await subject.disconnectVault(name: "ios", project: "app", account: nil, path: "/project")
        #expect(ui().contains("Remote builds of all projects still receive its secrets"))

        try await subject.disconnectVault(name: "android", project: "*", account: nil, path: "/project")
        #expect(ui().contains("Disconnected android from remote builds of all projects"))
        #expect(ui().components(separatedBy: "still receive").count == 2)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func disconnectReportsNoSuccessWhenItIsRefused() async throws {
        let subject = try await subject(value: "")
        let refusal = SecretsServiceError.refused("The vault isn't connected to this project.")
        given(service).disconnectVault(accountHandle: .any, serverURL: .any, name: .any, project: .any).willThrow(refusal)

        await #expect(throws: refusal) {
            try await subject.disconnectVault(name: "ios", project: "typo", account: nil, path: "/project")
        }
        #expect(!ui().contains("Disconnected"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func theOtherCommandsNameTheirVaultAndSecret() async throws {
        let subject = try await subject(value: "")
        given(service).createVault(accountHandle: .any, serverURL: .any, name: .any).willReturn()
        given(service).connectVault(accountHandle: .any, serverURL: .any, name: .any, project: .any).willReturn()
        given(service).deleteSecret(accountHandle: .any, serverURL: .any, vault: .any, name: .any).willReturn()
        given(service).deleteVault(accountHandle: .any, serverURL: .any, name: .any).willReturn()

        try await subject.createVault(name: "ios", account: nil, path: "/project")
        try await subject.connectVault(name: "ios", project: "*", account: nil, path: "/project")
        try await subject.delete(name: "NPM_TOKEN", vault: "ios", account: nil, path: "/project")
        try await subject.deleteVault(name: "ios", account: nil, path: "/project")

        let account = "resolved-account"
        verify(service).createVault(accountHandle: .value(account), serverURL: .any, name: .value("ios")).called(1)
        verify(service).connectVault(accountHandle: .value(account), serverURL: .any, name: .value("ios"), project: .value("*"))
            .called(1)
        verify(service).deleteSecret(
            accountHandle: .value(account),
            serverURL: .any,
            vault: .value("ios"),
            name: .value("NPM_TOKEN")
        ).called(1)
        verify(service).deleteVault(accountHandle: .value(account), serverURL: .any, name: .value("ios")).called(1)
    }

    private func subject(value: String) async throws -> SecretCommandService {
        SecretCommandService(
            configLoader: try await RunnerVolumeTestData.configLoader(),
            serverEnvironmentService: RunnerVolumeTestData.serverEnvironmentService(),
            secretsService: service,
            readValue: { value }
        )
    }
}
