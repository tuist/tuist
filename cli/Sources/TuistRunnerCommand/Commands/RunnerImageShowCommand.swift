import ArgumentParser
import TuistNooraExtension

public struct RunnerImageShowCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Show an image, its build state, and the sandbox template it boots from once converted."
    )

    @Argument(help: "Image ID, from 'tuist runner image list'.")
    var id: String

    @OptionGroup var options: RunnerProfileOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await RunnerImageShowCommandService().run(
            imageID: id,
            account: options.account,
            path: options.path,
            json: options.json
        )
    }
}
