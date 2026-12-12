import ArgumentParser
import Foundation
import TuistEnvKey

public struct ProjectShowCommand: AsyncParsableCommand {
    public init() {}
    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "show",
            _superCommandName: "project",
            abstract: "Show information about the specified project. Use --web to open the project in the browser."
        )
    }

    @Argument(
        help: "The project to show. The full handle must be in the format of account-handle/project-handle.",
        envKey: .projectShowFullHandle
    )
    var fullHandle: String?

    @Flag(
        help: "Open the project in the browser (prints the URL in non-interactive environments).",
        envKey: .projectShowWeb
    )
    var web: Bool = false

    @Flag(
        help: "The output in JSON format."
    )
    var json: Bool = false

    @Option(
        name: .shortAndLong,
        help: "The path to the Tuist project.",
        completion: .directory,
        envKey: .projectShowPath
    )
    var path: String?

    public func run() async throws {
        try await ProjectShowService().run(
            fullHandle: fullHandle,
            web: web,
            json: json,
            path: path
        )
    }
}
