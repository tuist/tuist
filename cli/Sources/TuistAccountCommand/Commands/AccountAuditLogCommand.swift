import ArgumentParser
import Foundation
import TuistNooraExtension
import TuistServer

struct AccountAuditLogCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "audit-log",
        abstract: "List who changed the account's vaults, webhooks, trust policies, images and Amp connections, newest first."
    )

    @Argument(help: "The account handle to list the events for.")
    var accountHandle: String

    @Option(name: .long, help: "Only events with this action.")
    var action: ServerAuditEventAction?

    @Option(name: .long, help: "Only events of this kind of resource.")
    var resourceType: ServerAuditEventResourceType?

    @Option(name: .long, help: "Results per page (1–100).")
    var pageSize = 20

    @Option(name: .long, help: "The cursor printed after the previous page.")
    var after: Int?

    @Option(
        name: .shortAndLong,
        help: "The path to the directory or a subdirectory of the project.",
        completion: .directory
    )
    var path: String?

    @Flag(name: .long, help: "Return the events and the next page's cursor as JSON.")
    var json = false

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        guard (1 ... 100).contains(pageSize) else { throw ValidationError("Page size must be 1–100.") }
    }

    func run() async throws {
        try await AccountAuditLogCommandService().run(
            accountHandle: accountHandle,
            action: action,
            resourceType: resourceType,
            pageSize: pageSize,
            after: after,
            path: path,
            json: json
        )
    }
}

extension ServerAuditEventAction: @retroactive ExpressibleByArgument {}
extension ServerAuditEventResourceType: @retroactive ExpressibleByArgument {}
