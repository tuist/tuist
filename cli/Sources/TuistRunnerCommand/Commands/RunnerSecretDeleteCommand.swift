import ArgumentParser
import Foundation

struct RunnerSecretDeleteCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "delete", abstract: "Delete a build secret.")

    @Argument(help: "The secret's name.")
    var name: String

    @OptionGroup var options: RunnerSecretOptions

    func run() async throws {
        try await RunnerSecretCommandService().delete(name: name, account: options.account, path: options.path)
    }
}
