import ArgumentParser
import Foundation

struct SecretDeleteCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete a secret from a vault."
    )

    @Argument(help: "The secret's name.")
    var name: String

    @Option(name: .long, help: "The vault that holds the secret.")
    var vault: String

    @Flag(name: .long, help: "Confirm deleting the secret.")
    var yes = false

    @OptionGroup var options: SecretOptions

    func validate() throws {
        guard yes else { throw ValidationError("Pass --yes to confirm deleting the secret.") }
    }

    func run() async throws {
        try await SecretCommandService().delete(
            name: name,
            vault: vault,
            account: options.account,
            path: options.path
        )
    }
}
