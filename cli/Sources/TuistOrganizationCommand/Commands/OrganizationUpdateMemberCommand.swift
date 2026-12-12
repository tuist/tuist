import ArgumentParser
import Foundation
import TuistEnvKey
import TuistServer

public struct OrganizationUpdateMemberCommand: AsyncParsableCommand {
    public init() {}
    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "member",
            _superCommandName: "update",
            abstract: "Update a member's role in your organization."
        )
    }

    @Argument(
        help: "The name of the organization containing the member to update.",
        envKey: .organizationUpdateMemberOrganizationName
    )
    var organizationName: String

    @Argument(
        help: "The username of the member you want to update.",
        envKey: .organizationUpdateMemberUsername
    )
    var username: String

    @Option(
        help: "The new role for the member (admin, user, or viewer).",
        completion: .list(["admin", "user", "viewer"]),
        envKey: .organizationUpdateMemberRole
    )
    var role: ServerOrganization.Member.Role

    @Option(
        name: .shortAndLong,
        help: "The path to the directory or a subdirectory of the project.",
        completion: .directory,
        envKey: .organizationUpdateMemberPath
    )
    var path: String?

    public func run() async throws {
        try await OrganizationUpdateMemberService().run(
            organizationName: organizationName,
            username: username,
            role: role,
            directory: path
        )
    }
}

extension ServerOrganization.Member.Role: @retroactive ExpressibleByArgument {
    public init?(argument: String) {
        switch argument {
        case "admin":
            self = .admin
        case "user":
            self = .user
        case "viewer":
            self = .viewer
        default:
            return nil
        }
    }
}
