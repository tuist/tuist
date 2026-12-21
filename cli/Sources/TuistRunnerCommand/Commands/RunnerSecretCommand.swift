import ArgumentParser
import Foundation

public struct RunnerSecretCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "secret",
        abstract: "Manage the account's build secrets, which runner jobs such as remote builds receive as environment variables.",
        subcommands: [RunnerSecretSetCommand.self, RunnerSecretListCommand.self, RunnerSecretDeleteCommand.self]
    )
}

struct RunnerSecretOptions: ParsableArguments {
    @Option(name: .long, help: "The account. Defaults to the project's.")
    var account: String?

    @Option(name: .long, help: "The directory with the project's configuration.")
    var path: String?
}
