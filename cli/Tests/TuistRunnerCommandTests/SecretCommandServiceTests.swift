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
    func aConnectionNamesAProjectAllOfThemOrARepository() throws {
        #expect(try SecretVaultConnectCommand.parse(["ios", "--project", "app"]).target
            .connection == .remoteBuilds(project: "app"))
        #expect(try SecretVaultConnectCommand.parse(["ios", "--all-projects"]).target.connection == .remoteBuilds(project: "*"))
        #expect(
            try SecretVaultDisconnectCommand.parse(["ios", "--repository", "acme/app"]).target.connection
                == .workflows(repository: "acme/app")
        )
        // Leaving the project out must not mean all of them.
        #expect(throws: (any Error).self) { try SecretVaultConnectCommand.parse(["ios"]) }
        #expect(throws: (any Error).self) {
            try SecretVaultConnectCommand.parse(["ios", "--project", "app", "--all-projects"])
        }
        #expect(throws: (any Error).self) {
            try SecretVaultConnectCommand.parse(["ios", "--repository", "acme/app", "--all-projects"])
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
         {"name":"shared","connections":{"remote_builds":["*"],"workflows":["acme/app"]},"secrets":[]},
         {"name":"releases","connections":{"remote_builds":[],"workflows":["acme/app","acme/site"]},"secrets":[]}]
        """)
        given(service).listVaults(accountHandle: .any, serverURL: .any).willReturn(vaults)

        try await subject.list(account: nil, path: "/project", json: false)

        #expect(ui().contains("android  not connected"))
        #expect(ui().contains("ios  remote builds of app, site"))
        #expect(ui().contains("  NPM_TOKEN  updated"))
        #expect(ui().contains("  KEY        updated"))
        #expect(ui().contains("shared  remote builds of all projects and workflows of acme/app"))
        #expect(ui().contains("releases  workflows of acme/app, acme/site"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func eventsShowsWhoReceivedASecretAndTheNextPage() async throws {
        let subject = try await subject(value: "")
        let events: ServerVaultEvents = try RunnerVolumeTestData.decode("""
        {"next_cursor":7,"events":[
          {"id":8,"type":"delivered","vault_name":"ios","secret_name":"NPM_TOKEN","project":"app","user":"ana",
           "workflow_job_id":42,"inserted_at":"2026-12-27T00:00:00Z"},
          {"id":6,"type":"delivered","vault_name":"releases","secret_name":"NPM_TOKEN","repository":"acme/app",
           "workflow_job_id":43,"inserted_at":"2026-12-27T00:00:00Z"},
          {"id":7,"type":"a_later_type","vault_name":"gone","project":"*","token_name":"ci","inserted_at":"2026-12-27T00:00:00Z"}]}
        """)
        given(service).listVaultEvents(
            accountHandle: .value("resolved-account"), serverURL: .any, vault: .value("ios"), secret: .value("NPM_TOKEN"),
            type: .value(.delivered), pageSize: .value(2), after: .value(9)
        ).willReturn(events)

        try await subject.events(
            vault: "ios", secret: "NPM_TOKEN", type: .delivered, pageSize: 2, after: 9,
            account: nil, path: "/project", json: false
        )

        #expect(ui().contains("delivered  vault ios  secret NPM_TOKEN  app  by ana  job 42"))
        #expect(ui().contains("vault releases  secret NPM_TOKEN  acme/app  job 43"))
        #expect(ui().contains("a_later_type  vault gone  all projects  by ci"))
        #expect(ui().contains("--after 7"))
    }

    @Test
    func deletingNeedsConfirmation() throws {
        #expect(throws: (any Error).self) { try SecretDeleteCommand.parse(["NPM_TOKEN", "--vault", "ios"]) }
        #expect(throws: (any Error).self) { try SecretVaultDeleteCommand.parse(["ios"]) }
        #expect(try SecretDeleteCommand.parse(["NPM_TOKEN", "--vault", "ios", "--yes"]).name == "NPM_TOKEN")
        #expect(try SecretVaultDeleteCommand.parse(["ios", "--yes"]).name == "ios")
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func disconnectSaysWhatStillReceivesTheSecrets() async throws {
        let subject = try await subject(value: "")
        given(service).disconnectVault(
            accountHandle: .any,
            serverURL: .any,
            name: .any,
            connection: .value(.remoteBuilds(project: "app"))
        )
        .willReturn([.remoteBuilds(project: "*")])
        given(service).disconnectVault(
            accountHandle: .any,
            serverURL: .any,
            name: .any,
            connection: .value(.remoteBuilds(project: "*"))
        )
        .willReturn([])

        try await subject.disconnectVault(name: "ios", connection: .remoteBuilds(project: "app"), account: nil, path: "/project")
        #expect(ui().contains("Its secrets still reach remote builds of all projects"))

        try await subject.disconnectVault(
            name: "android",
            connection: .remoteBuilds(project: "*"),
            account: nil,
            path: "/project"
        )
        #expect(ui().contains("Disconnected android from remote builds of all projects"))
        #expect(ui().components(separatedBy: "still reach").count == 2)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func disconnectReportsNoSuccessWhenItIsRefused() async throws {
        let subject = try await subject(value: "")
        let refusal = SecretsServiceError.refused("The vault isn't connected to this project.")
        given(service).disconnectVault(accountHandle: .any, serverURL: .any, name: .any, connection: .any).willThrow(refusal)

        await #expect(throws: refusal) {
            try await subject.disconnectVault(
                name: "ios",
                connection: .remoteBuilds(project: "typo"),
                account: nil,
                path: "/project"
            )
        }
        #expect(!ui().contains("Disconnected"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func theOtherCommandsNameTheirVaultAndSecret() async throws {
        let subject = try await subject(value: "")
        given(service).createVault(accountHandle: .any, serverURL: .any, name: .any).willReturn()
        given(service).connectVault(accountHandle: .any, serverURL: .any, name: .any, connection: .any).willReturn()
        given(service).deleteSecret(accountHandle: .any, serverURL: .any, vault: .any, name: .any).willReturn()
        given(service).deleteVault(accountHandle: .any, serverURL: .any, name: .any).willReturn()

        try await subject.createVault(name: "ios", account: nil, path: "/project")
        try await subject.connectVault(
            name: "ios",
            connection: .workflows(repository: "acme/app"),
            account: nil,
            path: "/project"
        )
        try await subject.delete(name: "NPM_TOKEN", vault: "ios", account: nil, path: "/project")
        try await subject.deleteVault(name: "ios", account: nil, path: "/project")

        let account = "resolved-account"
        verify(service).createVault(accountHandle: .value(account), serverURL: .any, name: .value("ios")).called(1)
        verify(service).connectVault(
            accountHandle: .value(account),
            serverURL: .any,
            name: .value("ios"),
            connection: .value(.workflows(repository: "acme/app"))
        ).called(1)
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
