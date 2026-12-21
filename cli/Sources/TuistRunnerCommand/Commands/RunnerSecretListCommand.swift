import ArgumentParser
import Foundation

struct RunnerSecretListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List the build secrets' names. Their values never leave Tuist."
    )

    @OptionGroup var options: RunnerSecretOptions

    func run() async throws {
        try await RunnerSecretCommandService().list(account: options.account, path: options.path)
    }
}
