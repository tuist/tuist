import ArgumentParser
import Foundation

struct SecretSetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Create a secret in a vault, or change its value.",
        discussion: """
        The value comes from standard input, as in `printf %s "$TOKEN" | tuist secret set NPM_TOKEN --vault ios`, or \
        from a prompt that does not echo it, so it stays out of the shell's history.
        """
    )

    @Argument(help: "The environment variable jobs see, such as NPM_TOKEN.")
    var name: String

    @Option(name: .long, help: "The vault that holds the secret.")
    var vault: String

    @OptionGroup var options: SecretOptions

    func run() async throws {
        try await SecretCommandService().set(
            name: name,
            vault: vault,
            account: options.account,
            path: options.path
        )
    }
}
