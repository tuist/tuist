import ArgumentParser
import Foundation
import TuistEnvKey

public struct ProjectDeleteCommand: AsyncParsableCommand {
    public init() {}
    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "delete",
            _superCommandName: "project",
            abstract: "Permanently delete a Tuist project and its data."
        )
    }

    @Argument(
        help: "The project to delete. Must be in the format of account-handle/project-handle.",
        envKey: .projectDeleteFullHandle
    )
    var fullHandle: String

    @Option(
        name: .shortAndLong,
        help: "The path to the directory or a subdirectory of the project.",
        completion: .directory,
        envKey: .projectDeletePath
    )
    var path: String?

    public func run() async throws {
        try await ProjectDeleteService().run(
            fullHandle: fullHandle,
            directory: path
        )
    }
}
