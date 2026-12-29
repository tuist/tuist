import ArgumentParser
import TuistNooraExtension

public struct RunnerImageBuildCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "build",
        abstract: "Build a registered image: Tuist builds its Dockerfile, if it has one, in an isolated VM, then converts the image to a sandbox template. Builds usually take a few minutes."
    )

    @Argument(help: "Image ID, from 'tuist runner image list'.")
    var id: String

    @Flag(name: .long, help: "Wait until the build converts or fails, printing each phase it reaches.")
    var wait = false

    @OptionGroup var options: RunnerProfileOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await RunnerImageBuildCommandService().run(
            imageID: id,
            wait: wait,
            account: options.account,
            path: options.path,
            json: options.json
        )
    }
}
