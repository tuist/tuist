import ArgumentParser
import Foundation

struct SecretListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List the vaults, their secrets and what receives them. Values never leave Tuist."
    )

    @OptionGroup var options: SecretOptions

    func run() async throws {
        try await SecretCommandService().list(account: options.account, path: options.path)
    }
}
