import ArgumentParser
import TuistNooraExtension

public struct SandboxUsageCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "usage",
        abstract: "Show what the account's sandboxes cost this billing period: minutes, value, credits, billed amount and projection."
    )

    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().usage(options: options.values)
    }
}
