import ArgumentParser
import TuistNooraExtension

public struct RunnerImageListCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List the account's images and their build states."
    )

    @OptionGroup var options: RunnerProfileOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await RunnerImageListCommandService().run(account: options.account, path: options.path, json: options.json)
    }
}
