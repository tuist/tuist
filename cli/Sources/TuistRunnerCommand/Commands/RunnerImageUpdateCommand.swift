import ArgumentParser
import Foundation
import TuistNooraExtension

public struct RunnerImageUpdateCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Build a new source or Dockerfile for an image, keeping its name and ID. The image runs its current source until the new one converts."
    )

    @Argument(help: "Image ID, from 'tuist runner image list'.")
    var id: String

    @Option(
        name: .long,
        help: "The new docker.io or ghcr.io reference by tag or SHA-256 digest. Without it or --dockerfile, the image's tag resolves again or its Dockerfile builds again."
    )
    var source: String?

    @Option(name: .long, help: "A new Dockerfile to build instead of a source, up to 64 KiB.")
    var dockerfile: String?

    public func validate() throws {
        if source != nil, dockerfile != nil {
            throw ValidationError("Pass --source or --dockerfile, not both.")
        }
    }

    @Flag(name: .long, help: "Wait until the update converts or fails.")
    var wait = false

    @OptionGroup var options: RunnerProfileOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await RunnerImageUpdateCommandService().run(
            imageID: id,
            source: source,
            dockerfile: try dockerfile.map { try String(contentsOfFile: $0, encoding: .utf8) },
            wait: wait,
            account: options.account,
            path: options.path,
            json: options.json
        )
    }
}
