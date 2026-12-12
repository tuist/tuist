import ArgumentParser
import Foundation
import TuistServer

public struct ProjectUpdateCommand: AsyncParsableCommand {
    public init() {}
    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "update",
            _superCommandName: "project",
            abstract: "Update project settings."
        )
    }

    @Argument(
        help:
        "The full handle of the project to update. Must be in the format of account-handle/project-handle."
    )
    var fullHandle: String?

    @Option(
        help: "Set the default branch name for the repository linked to the project."
    )
    var defaultBranch: String?

    @Option(
        help:
        "Set the project's visibility ('private' or 'public'). Private projects are accessible only to members; public projects are accessible by anyone."
    )
    var visibility: ServerProject.Visibility?

    @Option(help: "Set the sandbox prebuild interval in hours: 6, 24 (daily), 168 (weekly), or 0 to disable.")
    var sandboxPrebuildIntervalHours: Int?

    @Option(
        name: .shortAndLong,
        help: "The path to the Tuist project.",
        completion: .directory
    )
    var path: String?

    public func run() async throws {
        try await ProjectUpdateService()
            .run(
                fullHandle: fullHandle,
                defaultBranch: defaultBranch,
                visibility: visibility,
                path: path,
                sandboxPrebuildIntervalHours: sandboxPrebuildIntervalHours
            )
    }
}

extension ServerProject.Visibility: @retroactive ExpressibleByArgument {}
