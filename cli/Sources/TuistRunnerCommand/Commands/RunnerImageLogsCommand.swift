import ArgumentParser
import TuistNooraExtension

public struct RunnerImageLogsCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "logs",
        abstract: "Print the output of an image's Dockerfile build, by default its latest: live while it builds, kept once it ends."
    )

    @Argument(help: "Image ID, from 'tuist runner image list'.")
    var id: String

    @Option(name: .long, help: "A build ID from 'tuist runner image builds'. Default: the latest build.")
    var build: String?

    @OptionGroup var options: RunnerProfileOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await RunnerImageLogsCommandService().run(
            imageID: id,
            buildID: build,
            account: options.account,
            path: options.path,
            json: options.json
        )
    }
}
