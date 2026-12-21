import ArgumentParser
import TuistNooraExtension

public struct RunnerImageVersionsCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "versions",
        abstract: "List the sources an image converted, newest first, and which one it runs now."
    )

    @Argument(help: "Image ID, from 'tuist runner image list'.")
    var id: String

    @OptionGroup var options: RunnerProfileOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await RunnerImageVersionsCommandService().run(
            imageID: id,
            account: options.account,
            path: options.path,
            json: options.json
        )
    }
}
