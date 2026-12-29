import Foundation
import Noora
import Path
import TuistConfigLoader
import TuistEnvironment
import TuistNooraExtension
import TuistServer

struct AccountAuditLogCommandService {
    private let listAuditEventsService: ListAuditEventsServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading

    init(
        listAuditEventsService: ListAuditEventsServicing = ListAuditEventsService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.listAuditEventsService = listAuditEventsService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
    }

    func run(
        accountHandle: String,
        action: ServerAuditEventAction?,
        resourceType: ServerAuditEventResourceType?,
        pageSize: Int,
        after: Int?,
        path: String?,
        json: Bool
    ) async throws {
        let path = try await Environment.current.pathRelativeToWorkingDirectory(path)
        let config = try await configLoader.loadConfig(path: path)
        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)

        let response = try await listAuditEventsService.listAuditEvents(
            accountHandle: accountHandle,
            serverURL: serverURL,
            action: action,
            resourceType: resourceType,
            pageSize: pageSize,
            after: after
        )

        if json {
            try Noora.current.json(response)
            return
        }

        guard !response.events.isEmpty else {
            Noora.current.passthrough("No events found.\n")
            return
        }

        // Lines, because a table cuts names short in a narrow terminal.
        for event in response.events {
            let details: [String?] = [
                Formatters.formatDate(event.inserted_at),
                event.action,
                "\(event.resource_type) \(event.resource_name ?? event.resource_id)",
                event.resource_type == "vault_secret" ? event.vault_name.map { "in vault \($0)" } : nil,
                event.project.map { $0 == "*" ? "all projects" : "project \($0)" },
                "by \([event.actor_type, event.actor_name].compactMap { $0 }.joined(separator: " "))",
            ]
            Noora.current.passthrough("\(details.compactMap { $0 }.joined(separator: "  "))\n")
        }
        if let cursor = response.next_cursor {
            Noora.current.passthrough("Pass --after \(cursor) for the next page.\n")
        }
    }
}
