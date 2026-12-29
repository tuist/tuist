import ArgumentParser
import Foundation

public struct OrganizationRemoveCommand: ParsableCommand {
    public init() {}
    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "remove",
            _superCommandName: "organization",
            abstract: "Remove members, cancel pending invitations, or remove SSO configuration from an organization.",
            subcommands: [
                OrganizationRemoveInviteCommand.self,
                OrganizationRemoveMemberCommand.self,
                OrganizationRemoveSSOCommand.self,
            ]
        )
    }
}
