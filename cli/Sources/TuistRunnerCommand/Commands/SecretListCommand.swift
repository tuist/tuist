import ArgumentParser
import Foundation
import TuistNooraExtension

struct SecretListCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List the vaults, their secrets and what receives them. Values never leave Tuist."
    )

    @OptionGroup var options: SecretOptions

    @Flag(name: .long, help: "Return the vaults as JSON.")
    var json = false

    var jsonThroughNoora: Bool { true }

    func run() async throws {
        try await SecretCommandService().list(account: options.account, path: options.path, json: json)
    }
}
