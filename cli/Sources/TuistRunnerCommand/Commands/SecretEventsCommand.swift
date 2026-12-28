import ArgumentParser
import Foundation
import TuistNooraExtension
import TuistServer

struct SecretEventsCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "events",
        abstract: "List who changed the vaults, and which jobs received a secret or were refused one, newest first."
    )

    @Option(name: .long, help: "Only this vault's events, also once it is deleted.")
    var vault: String?

    @Option(name: .long, help: "Only events of secrets with this name, also once they are deleted.")
    var secret: String?

    @Option(
        name: .long,
        help: "Only events of this type: \(ServerVaultEventType.allCases.map(\.rawValue).joined(separator: ", "))."
    )
    var type: ServerVaultEventType?

    @Option(name: .long, help: "Results per page (1–100).")
    var pageSize = 20

    @Option(name: .long, help: "The cursor printed after the previous page.")
    var after: Int?

    @OptionGroup var options: SecretOptions

    @Flag(name: .long, help: "Return the events and the next page's cursor as JSON.")
    var json = false

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        guard (1 ... 100).contains(pageSize) else { throw ValidationError("Page size must be 1–100.") }
    }

    func run() async throws {
        try await SecretCommandService().events(
            vault: vault,
            secret: secret,
            type: type,
            pageSize: pageSize,
            after: after,
            account: options.account,
            path: options.path,
            json: json
        )
    }
}

extension ServerVaultEventType: @retroactive ExpressibleByArgument {}
