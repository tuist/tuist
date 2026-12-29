import ArgumentParser
import TuistNooraExtension

public struct BuildReleaseCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(commandName: "release", abstract: "Records a release for an existing build.")
    }

    @Argument(help: "The ID of the released build.")
    var buildId: String

    @Option(help: "The released version, for example 1.2.0.")
    var version: String

    @Option(help: "The release channel. Defaults to production.")
    var channel: String?

    @Option(help: "The release time in ISO 8601 format, for example 2026-01-02T12:00:00Z.")
    var releasedAt: String?

    @Option(
        name: [.customLong("project"), .customShort("P")],
        help: "The full handle of the project. Must be in the format of account-handle/project-handle."
    )
    var project: String?

    @Option(
        name: .shortAndLong,
        help: "The path to the directory or a subdirectory of the project.",
        completion: .directory
    )
    var path: String?

    @Flag(help: "The output in JSON format.")
    var json: Bool = false

    public var jsonThroughNoora: Bool = true

    public func run() async throws {
        try await BuildReleaseCommandService().run(
            fullHandle: project,
            path: path,
            buildId: buildId,
            version: version,
            channel: channel,
            releasedAt: releasedAt,
            json: json
        )
    }
}
