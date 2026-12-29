import ArgumentParser
import TuistNooraExtension

public struct DependenciesCommand: ParsableCommand {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "dependencies",
            abstract: "Inspect dependencies reported by builds.",
            subcommands: [DependenciesListCommand.self]
        )
    }
}

struct DependenciesListCommand: AsyncParsableCommand, NooraReadyCommand {
    static var configuration: CommandConfiguration {
        CommandConfiguration(commandName: "list", abstract: "List the dependencies reported for a build.")
    }

    @Argument(help: "The ID of the build or run.")
    var buildId: String

    @Option(help: .hidden)
    var buildSystem: String?

    @Option(
        name: [.customLong("project"), .customShort("P")],
        help: "The full project handle in the format account-handle/project-handle."
    )
    var project: String?

    @Option(name: .shortAndLong, help: "The path to the project or a subdirectory.", completion: .directory)
    var path: String?

    @Option(help: "The page number to fetch (1-indexed).")
    var page: Int = 1

    @Flag(help: "Output the inventory in JSON format.")
    var json = false

    var jsonThroughNoora = true

    func validate() throws {
        guard (1 ... 100_000).contains(page) else { throw ValidationError("--page must be between 1 and 100000.") }
    }

    func run() async throws {
        try await DependenciesListCommandService().run(
            fullHandle: project,
            path: path,
            buildSystem: buildSystem,
            buildId: buildId,
            page: page,
            json: json
        )
    }
}
