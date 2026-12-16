import ArgumentParser
import TuistNooraExtension

public struct RunnerImageUpdateCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Build a new source for an image, keeping its name and ID. The image runs its current source until the new one converts."
    )

    @Argument(help: "Image ID, from 'tuist runner image list'.")
    var id: String

    @Option(
        name: .long,
        help: "The new fully qualified docker.io or ghcr.io reference with a SHA-256 digest. It must be pullable without credentials and linux/amd64."
    )
    var source: String

    @Flag(name: .long, help: "Wait until the update converts or fails.")
    var wait = false

    @OptionGroup var options: RunnerProfileOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await RunnerImageUpdateCommandService().run(
            imageID: id,
            source: source,
            wait: wait,
            account: options.account,
            path: options.path,
            json: options.json
        )
    }
}
