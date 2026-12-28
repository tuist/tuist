import ArgumentParser
import Foundation

public struct SecretCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "secret",
        abstract: "Manage the account's secrets, which remote builds receive as environment variables.",
        discussion: """
        Secrets live in vaults. Connect a vault to a project, and the project's remote builds receive its secrets when \
        someone signed in who can manage the account's secrets starts them.
        """,
        subcommands: [
            SecretSetCommand.self,
            SecretListCommand.self,
            SecretDeleteCommand.self,
            SecretEventsCommand.self,
            SecretVaultCommand.self,
        ]
    )
}

struct SecretOptions: ParsableArguments {
    @Option(name: .long, help: "The account. Defaults to the project's.")
    var account: String?

    @Option(name: .long, help: "The directory with the project's configuration.")
    var path: String?
}
