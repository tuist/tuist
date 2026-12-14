import ArgumentParser
import Foundation
import TuistEnvKey

public struct OrganizationDeleteCommand: AsyncParsableCommand {
    public init() {}
    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "delete",
            _superCommandName: "organization",
            abstract: "Permanently delete an organization and all of its projects."
        )
    }

    @Argument(
        help: "The name of the organization to delete.",
        envKey: .organizationDeleteOrganizationName
    )
    var organizationName: String

    @Option(
        name: .shortAndLong,
        help: "The path to the directory or a subdirectory of the project.",
        completion: .directory,
        envKey: .organizationDeletePath
    )
    var path: String?

    public func run() async throws {
        try await OrganizationDeleteService().run(
            organizationName: organizationName,
            directory: path
        )
    }
}
