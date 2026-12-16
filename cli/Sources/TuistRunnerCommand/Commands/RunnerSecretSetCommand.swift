import ArgumentParser
import Foundation

struct RunnerSecretSetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Create or replace a build secret.",
        discussion: """
        The value comes from standard input, as in `printf %s "$TOKEN" | tuist runner secret set GITHUB_TOKEN`, \
        or from a prompt that does not echo it, so it stays out of the shell's history.
        """
    )

    @Argument(help: "The environment variable the job sees, such as GITHUB_TOKEN.")
    var name: String

    @OptionGroup var options: RunnerSecretOptions

    func run() async throws {
        try await RunnerSecretCommandService().set(name: name, account: options.account, path: options.path)
    }
}
