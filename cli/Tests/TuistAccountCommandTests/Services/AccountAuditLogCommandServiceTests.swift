import Foundation
import Mockable
import Testing
import TuistConfigLoader
import TuistEnvironmentTesting
import TuistNooraTesting
import TuistServer

@testable import TuistAccountCommand

struct AccountAuditLogCommandServiceTests {
    private let subject: AccountAuditLogCommandService
    private let listAuditEventsService = MockListAuditEventsServicing()

    init() {
        let serverURL = URL(string: "https://test.tuist.dev")!
        let serverEnvironmentService = MockServerEnvironmentServicing()
        let configLoader = MockConfigLoading()
        given(configLoader).loadConfig(path: .any).willReturn(.test(url: serverURL))
        given(serverEnvironmentService).url(configServerURL: .value(serverURL)).willReturn(serverURL)
        subject = AccountAuditLogCommandService(
            listAuditEventsService: listAuditEventsService,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader
        )
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func showsWhatChangedAndWhoChangedIt() async throws {
        let date = Date(timeIntervalSince1970: 0)
        given(listAuditEventsService).listAuditEvents(
            accountHandle: .value("team"), serverURL: .any, action: .value(.deleted), resourceType: .value(.vault_secret),
            pageSize: .value(3), after: .value(9)
        ).willReturn(.init(
            events: [
                .init(
                    action: "deleted", actor_name: "ana", actor_type: "user", id: 8, inserted_at: date,
                    resource_id: "1", resource_name: "NPM_TOKEN", resource_type: "vault_secret", vault_name: "ios"
                ),
                .init(
                    action: "connected", actor_type: "system", id: 7, inserted_at: date, project: "*",
                    resource_id: "2", resource_name: "ios", resource_type: "vault", vault_name: "ios"
                ),
                .init(
                    action: "a_later_action", actor_name: "ci", actor_type: "account_token", id: 6, inserted_at: date,
                    resource_id: "3", resource_type: "a_later_type"
                ),
            ],
            next_cursor: 6
        ))

        try await subject.run(
            accountHandle: "team", action: .deleted, resourceType: .vault_secret, pageSize: 3, after: 9, path: nil,
            json: false
        )

        #expect(ui().contains("deleted  vault_secret NPM_TOKEN  in vault ios  by user ana"))
        #expect(ui().contains("connected  vault ios  all projects  by system"))
        #expect(ui().contains("a_later_action  a_later_type 3  by account_token ci"))
        #expect(ui().contains("--after 6"))
    }

    @Test
    func parsesFiltersAndRefusesUnknownOnes() throws {
        let command = try AccountAuditLogCommand.parse(["team", "--resource-type", "vault_secret", "--action", "deleted"])
        #expect(command.resourceType == .vault_secret)
        #expect(command.action == .deleted)
        #expect(throws: (any Error).self) { try AccountAuditLogCommand.parse(["team", "--action", "exploded"]) }
        #expect(throws: (any Error).self) { try AccountAuditLogCommand.parse(["team", "--page-size", "101"]) }
    }
}
