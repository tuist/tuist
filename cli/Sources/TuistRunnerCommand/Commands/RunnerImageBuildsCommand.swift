import ArgumentParser
import TuistNooraExtension

public struct RunnerImageBuildsCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "builds",
        abstract: "List an image's latest builds, its first and its updates', newest first."
    )

    @Argument(help: "Image ID, from 'tuist runner image list'.")
    var id: String

    @OptionGroup var options: RunnerProfileOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await RunnerImageBuildsCommandService().run(
            imageID: id,
            account: options.account,
            path: options.path,
            json: options.json
        )
    }
}
